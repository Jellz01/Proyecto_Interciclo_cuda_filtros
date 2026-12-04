/*
 * UPSGlam · Pruebas automatizadas de carga, estrés y recuperación (k6)
 *
 * Mide el PROCESAMIENTO COMPLETO desde la perspectiva de la app móvil, usando los mismos endpoints:
 *   login (Supabase Auth vía backend) -> POST /api/processing (multipart) -> GET /api/processing/{id}
 *   (consultas hasta estado terminal) -> descarga de la imagen resultado (URL firmada de Supabase Storage).
 * Una respuesta 202 (tarea aceptada) NO se cuenta como procesamiento completado.
 *
 * Uso (ver run_all.sh):
 *   k6 run -e MODE=load     -e BASE_URL=http://IP:8080 --out csv=results/raw_load.csv     upsglam_load.js
 *   k6 run -e MODE=stress   ...
 *   k6 run -e MODE=recovery ...
 *   k6 run -e MODE=smoke    ...   (validación rápida / obtener hash de referencia)
 */
import http from 'k6/http';
import { check, sleep } from 'k6';
import { SharedArray } from 'k6/data';
import { Counter, Rate, Trend } from 'k6/metrics';
import crypto from 'k6/crypto';
import exec from 'k6/execution';

// ------------------------------------------------------------------ configuración
const BASE_URL = (__ENV.BASE_URL || 'http://localhost:8080').replace(/\/$/, '');
const MODE = __ENV.MODE || 'smoke';
const IMAGE = __ENV.IMAGE || 'data/escenario_1280x720.jpg';
const IMAGE_W = parseInt(__ENV.IMAGE_W || '1280');
const IMAGE_H = parseInt(__ENV.IMAGE_H || '720');
const FILTER = __ENV.FILTER || 'mean';
const PARAMS = __ENV.PARAMS || '{"kernel_size":9}';
const POLL_MS = parseInt(__ENV.POLL_MS || '500');
const MAX_WAIT_S = parseInt(__ENV.MAX_WAIT_S || '180');
const REF_SHA256 = __ENV.REF_SHA256 || ''; // hash del resultado validado del mismo escenario
const LEVELS = (__ENV.LEVELS || '4,8,16').split(',').map(Number);
const LEVEL_DURATION = __ENV.LEVEL_DURATION || '2m';
const STRESS_STEPS = (__ENV.STRESS_STEPS || '16,24,32,48,64').split(',').map(Number);
const STRESS_STEP_DURATION = __ENV.STRESS_STEP_DURATION || '1m';
const RECOVERY_VUS = parseInt(__ENV.RECOVERY_VUS || '4');
const RECOVERY_DURATION = __ENV.RECOVERY_DURATION || '2m';
const WARMUP_DURATION = __ENV.WARMUP_DURATION || '45s';

const users = new SharedArray('users', () => JSON.parse(open(__ENV.USERS_FILE || 'data/users.json')));
const imageBin = open(IMAGE, 'b');

// ------------------------------------------------------------------ métricas propias
const tComplete = new Trend('processing_complete_ms', true);   // envío -> imagen final descargada (solo éxitos)
const tServerTotal = new Trend('server_total_ms', true);       // total registrado por el backend
const tQueueWait = new Trend('server_queue_wait_ms', true);    // espera en cola del backend
const tGpuService = new Trend('gpu_service_ms', true);         // ida y vuelta HTTP al servicio PyCUDA
const tGpuKernel = new Trend('gpu_kernel_ms', true);           // eventos CUDA (reportado por el servicio)
const cOk = new Counter('processing_ok');
const cFailed = new Counter('processing_failed');
const cRejected = new Counter('processing_rejected');
const cTimeout = new Counter('processing_timeout');
const cHttpError = new Counter('processing_http_error');
const rSuccess = new Rate('processing_success_rate');
const cCorrespondence = new Counter('correspondence_errors');
const cResultMismatch = new Counter('result_hash_mismatch');
const cPolls = new Counter('status_polls');

// ------------------------------------------------------------------ escenarios
function stagesFor(mode) {
  const sc = {};
  const warm = { executor: 'constant-vus', vus: 2, duration: WARMUP_DURATION, tags: { stage: 'warmup' }, gracefulStop: '60s' };
  if (mode === 'smoke') {
    sc.smoke = { executor: 'shared-iterations', vus: 1, iterations: 3, tags: { stage: 'smoke' } };
  } else if (mode === 'load') {
    sc.warmup = warm;
    let start = durS(WARMUP_DURATION) + 60;
    LEVELS.forEach((v, i) => {
      sc[`load_l${i + 1}`] = {
        executor: 'constant-vus', vus: v, duration: LEVEL_DURATION, startTime: `${start}s`,
        tags: { stage: `load_l${i + 1}_${v}vu` }, gracefulStop: '120s',
      };
      start += durS(LEVEL_DURATION) + 120; // pausa para drenar la cola entre niveles
    });
  } else if (mode === 'stress') {
    sc.warmup = warm;
    sc.stress = {
      executor: 'ramping-vus', startVUs: STRESS_STEPS[0], startTime: `${durS(WARMUP_DURATION) + 60}s`,
      stages: STRESS_STEPS.map((v) => ({ target: v, duration: STRESS_STEP_DURATION })),
      tags: { stage: 'stress' }, gracefulRampDown: '60s', gracefulStop: '120s',
    };
  } else if (mode === 'recovery') {
    sc.recovery = { executor: 'constant-vus', vus: RECOVERY_VUS, duration: RECOVERY_DURATION, tags: { stage: 'recovery' }, gracefulStop: '120s' };
  }
  return sc;
}

function durS(d) {
  const m = /^(\d+)(s|m)$/.exec(d);
  return m ? parseInt(m[1]) * (m[2] === 'm' ? 60 : 1) : 60;
}

export const options = {
  scenarios: stagesFor(MODE),
  setupTimeout: '120s',
  summaryTrendStats: ['avg', 'min', 'med', 'p(90)', 'p(95)', 'max', 'count'],
  thresholds: MODE === 'stress'
    ? {
        // CONDICIONES DE FINALIZACIÓN DEL ESTRÉS (definidas antes de la prueba):
        // se detiene si >50 % de procesamientos fallan/rechazan, o si p95 completo > 120 s.
        'processing_success_rate{stage:stress}': [{ threshold: 'rate>0.5', abortOnFail: true, delayAbortEval: '60s' }],
        'processing_complete_ms{stage:stress}': [{ threshold: 'p(95)<120000', abortOnFail: true, delayAbortEval: '60s' }],
      }
    : { processing_success_rate: ['rate>0'] },
};

// ------------------------------------------------------------------ setup: autenticación real
export function setup() {
  const sessions = [];
  for (const u of users) {
    const r = http.post(`${BASE_URL}/api/auth/login`, JSON.stringify({ email: u.email, password: u.password }),
      { headers: { 'Content-Type': 'application/json' }, tags: { name: 'auth_login' } });
    if (r.status === 200) sessions.push({ token: r.json('accessToken'), userId: r.json('userId'), email: u.email });
    else console.error(`login falló ${u.email}: ${r.status} ${r.body}`);
    sleep(0.2); // evita el rate limit de Supabase Auth
  }
  if (sessions.length === 0) exec.test.abort('Ningún usuario pudo iniciar sesión');
  console.log(`MODE=${MODE} BASE_URL=${BASE_URL} usuarios=${sessions.length} filtro=${FILTER} params=${PARAMS} imagen=${IMAGE}`);
  return { sessions };
}

// ------------------------------------------------------------------ iteración = 1 procesamiento completo
export default function (data) {
  const s = data.sessions[(exec.vu.idInTest - 1) % data.sessions.length];
  const auth = { Authorization: `Bearer ${s.token}` };
  const stage = exec.scenario.name;
  const key = `k6-${exec.vu.idInTest}-${exec.vu.iterationInInstance}-${Date.now()}`;

  const t0 = Date.now();
  const sub = http.post(`${BASE_URL}/api/processing`, {
    file: http.file(imageBin, IMAGE.split('/').pop(), IMAGE.endsWith('.png') ? 'image/png' : 'image/jpeg'),
    filter: FILTER,
    params: PARAMS,
  }, { headers: { ...auth, 'Idempotency-Key': key }, tags: { name: 'submit' }, timeout: '60s' });

  if (sub.status === 429) {
    cRejected.add(1, {});
    rSuccess.add(false, {});
    sleep(1);
    return;
  }
  if (sub.status !== 202) {
    cHttpError.add(1, { code: String(sub.status) });
    rSuccess.add(false, {});
    console.warn(`submit HTTP ${sub.status}: ${String(sub.body).substring(0, 200)}`);
    sleep(1);
    return;
  }
  const requestId = sub.json('requestId');

  // consultas hasta estado terminal
  let st = null;
  const deadline = t0 + MAX_WAIT_S * 1000;
  while (Date.now() < deadline) {
    sleep(POLL_MS / 1000);
    const g = http.get(`${BASE_URL}/api/processing/${requestId}`, { headers: auth, tags: { name: 'poll' } });
    cPolls.add(1, {});
    if (g.status !== 200) continue;
    st = g.json();
    if (['COMPLETED', 'FAILED', 'REJECTED'].includes(st.status)) break;
  }

  if (!st || !['COMPLETED', 'FAILED', 'REJECTED'].includes(st.status)) {
    cTimeout.add(1, { request_id: requestId });
    rSuccess.add(false, {});
    return;
  }
  if (st.status === 'REJECTED') { cRejected.add(1, {}); rSuccess.add(false, {}); return; }
  if (st.status === 'FAILED') {
    cFailed.add(1, { code: st.error ? st.error.code : 'NA' });
    rSuccess.add(false, {});
    return;
  }

  // verificación automática de correspondencia solicitud-usuario-resultado
  const corr = check(st, {
    'resultado pertenece a la solicitud': (x) => x.requestId === requestId,
    'resultado pertenece al usuario': (x) => x.userId === s.userId,
    'dimensiones coinciden': (x) => x.width === IMAGE_W && x.height === IMAGE_H,
    'filtro correcto': (x) => x.filter === FILTER,
    'tiene URL de resultado': (x) => !!x.resultUrl,
  });
  if (!corr) cCorrespondence.add(1, { request_id: requestId });

  // recuperación de la imagen final (parte del tiempo medido)
  const img = http.get(st.resultUrl, { responseType: 'binary', tags: { name: 'download_result' }, timeout: '60s' });
  const t1 = Date.now();
  const bytes = img.body ? new Uint8Array(img.body) : new Uint8Array(0);
  const validPng = img.status === 200 && bytes.length > 8 && bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e && bytes[3] === 0x47;
  check(img, { 'imagen resultado PNG válida': () => validPng });
  if (!validPng) { cFailed.add(1, { code: 'DOWNLOAD_INVALID' }); rSuccess.add(false, {}); return; }

  if (REF_SHA256) {
    const h = crypto.sha256(img.body, 'hex');
    if (!check(h, { 'resultado igual al validado (sha256)': (x) => x === REF_SHA256 })) cResultMismatch.add(1, { request_id: requestId });
  } else if (MODE === 'smoke') {
    console.log(`SHA256 resultado de referencia (${requestId}): ${crypto.sha256(img.body, 'hex')}`);
  }

  const tags = { request_id: requestId };
  tComplete.add(t1 - t0, tags);
  cOk.add(1, {});
  rSuccess.add(true, {});
  if (st.timings) {
    if (st.timings.totalMs != null) tServerTotal.add(st.timings.totalMs, tags);
    if (st.timings.queueWaitMs != null) tQueueWait.add(st.timings.queueWaitMs, tags);
    if (st.timings.gpuServiceMs != null) tGpuService.add(st.timings.gpuServiceMs, tags);
  }
  if (st.gpuMetrics && st.gpuMetrics.gpuTime != null) tGpuKernel.add(st.gpuMetrics.gpuTime, tags);
}

export function handleSummary(data) {
  const ts = new Date().toISOString().replace(/[:.]/g, '-');
  const m = data.metrics;
  const pick = (k, f) => (m[k] && m[k].values && m[k].values[f] !== undefined ? m[k].values[f] : null);
  const brief = {
    mode: MODE, baseUrl: BASE_URL, filter: FILTER, params: PARAMS, image: IMAGE,
    completed: pick('processing_ok', 'count'), failed: pick('processing_failed', 'count'),
    rejected: pick('processing_rejected', 'count'), timeouts: pick('processing_timeout', 'count'),
    httpErrors: pick('processing_http_error', 'count'),
    complete_ms_median: pick('processing_complete_ms', 'med'), complete_ms_p95: pick('processing_complete_ms', 'p(95)'),
    gpu_kernel_ms_median: pick('gpu_kernel_ms', 'med'), queue_wait_ms_median: pick('server_queue_wait_ms', 'med'),
    http_reqs: pick('http_reqs', 'count'), http_req_duration_p95: pick('http_req_duration', 'p(95)'),
    correspondence_errors: pick('correspondence_errors', 'count'), result_hash_mismatch: pick('result_hash_mismatch', 'count'),
  };
  return {
    [`results/summary_${MODE}_${ts}.json`]: JSON.stringify(data, null, 2),
    stdout: `\n===== UPSGlam ${MODE} =====\n${JSON.stringify(brief, null, 2)}\n` +
      '(Estadísticas por etapa: python3 analyze.py results/raw_*.csv)\n',
  };
}
