#!/usr/bin/env bash
# =====================================================================
# UPSGlam · Pruebas funcionales automatizadas (API que usa la APK)
# Genera evidencia en docs/evidencias/funcionales_<fecha>.txt con PASS/FAIL.
#
# Uso:
#   BASE_URL=http://localhost:8080 ./scripts/pruebas_funcionales.sh
#   # opcional, prueba de recuperación (detiene y reinicia el servicio GPU):
#   GPU_STOP_CMD="docker stop gpu-mock" GPU_START_CMD="docker start gpu-mock" ./scripts/pruebas_funcionales.sh
#   # con Compose en el servidor:
#   GPU_STOP_CMD="docker compose stop gpu-service" GPU_START_CMD="docker compose start gpu-service" ...
# =====================================================================
cd "$(dirname "$0")/.."
BASE="${BASE_URL:-http://localhost:8080}"
DATA=loadtest/data
TS=$(date +%Y%m%d_%H%M%S)
mkdir -p docs/evidencias
OUT=docs/evidencias/funcionales_$TS.txt
PASS=0; FAIL=0
RUN=$(date +%s)

log() { printf '%b\n' "$*" | tee -a "$OUT"; }
json() { python3 -c "import sys,json
try:
  d=json.load(sys.stdin)
  for k in '$1'.split('.'):
    d=d[int(k)] if isinstance(d,list) else d.get(k)
  print('' if d is None else d)
except Exception: print('')"; }
check() { # id descripcion esperado obtenido
  if [ "$3" == "$4" ]; then PASS=$((PASS+1)); log "  ✅ PASS $1 · $2 (esperado=$3 obtenido=$4)";
  else FAIL=$((FAIL+1)); log "  ❌ FAIL $1 · $2 (esperado=$3 obtenido=$4)"; fi
}
req() { # metodo url token [args curl...] -> imprime el código HTTP; cuerpo en /tmp/upsglam_body
  local m=$1 u=$2 t=$3; shift 3
  if [ -n "$t" ]; then
    curl -s -o /tmp/upsglam_body -w "%{http_code}" -X "$m" -H "Authorization: Bearer $t" "$@" "$BASE$u"
  else
    curl -s -o /tmp/upsglam_body -w "%{http_code}" -X "$m" "$@" "$BASE$u"
  fi
}
body() { cat /tmp/upsglam_body; }
wait_done() { # token requestId -> estado final
  for i in $(seq 1 90); do
    st=$(req GET /api/processing/$2 "$1" >/dev/null; body | json status)
    case "$st" in COMPLETED|FAILED|REJECTED) echo "$st"; return;; esac
    sleep 1
  done; echo TIMEOUT
}

log "===== UPSGlam · Pruebas funcionales · $(date) · BASE_URL=$BASE ====="
log "GPU: $(curl -s $BASE/api/health)"

# ---------- F-01 / F-02 Registro, login, logout ----------
log "\n[F-01/F-02] Registro e inicio de sesión (Supabase Auth)"
EA="func_a_$RUN@upsglam.test"; EB="func_b_$RUN@upsglam.test"; PW="Prueba123"
c=$(req POST /api/auth/register "" -H "Content-Type: application/json" -d "{\"email\":\"$EA\",\"password\":\"$PW\",\"username\":\"fa$RUN\"}")
check F-01 "registro usuario A" 200 "$c"
c=$(req POST /api/auth/register "" -H "Content-Type: application/json" -d "{\"email\":\"$EB\",\"password\":\"$PW\",\"username\":\"fb$RUN\"}")
check F-01 "registro usuario B" 200 "$c"
c=$(req POST /api/auth/login "" -H "Content-Type: application/json" -d "{\"email\":\"$EA\",\"password\":\"$PW\"}"); TA=$(body | json accessToken); UA=$(body | json userId)
check F-02 "login A" 200 "$c"
c=$(req POST /api/auth/login "" -H "Content-Type: application/json" -d "{\"email\":\"$EB\",\"password\":\"$PW\"}"); TB=$(body | json accessToken); UB=$(body | json userId)
check F-02 "login B" 200 "$c"
c=$(req POST /api/auth/login "" -H "Content-Type: application/json" -d "{\"email\":\"$EA\",\"password\":\"incorrecta\"}")
check F-02 "login con contraseña incorrecta rechazado" 401 "$c"
c=$(req GET /api/me "$TA"); log "  perfil A: $(body)"
check F-01 "perfil creado y vinculado (GET /api/me)" "$UA" "$(body | json id)"

# ---------- F-03 sin token ----------
log "\n[F-03] Operación protegida sin token / token inválido"
check F-03 "GET /api/me sin token" 401 "$(req GET /api/me '')"
check F-03 "GET /api/me token inválido" 401 "$(req GET /api/me 'abc.def.ghi')"

# ---------- F-08..F-11 Entradas inválidas ----------
log "\n[F-08..F-11] Entradas inválidas (deben rechazarse ANTES de la GPU)"
c=$(req POST /api/processing "$TA" -F file=@$DATA/no_es_imagen.png -F filter=mean); log "  $(body)"
check F-08 "archivo no válido" 415 "$c"
c=$(req POST /api/processing "$TA" -F file=@$DATA/demasiado_grande_5000x4000.png -F filter=mean); log "  $(body)"
check F-09 "imagen que supera los límites (5000x4000)" 422 "$c"
c=$(req POST /api/processing "$TA" -F file=@$DATA/escenario_1280x720.jpg -F filter=blur); log "  $(body)"
check F-10 "filtro desconocido" 400 "$c"
c=$(req POST /api/processing "$TA" -F file=@$DATA/escenario_1280x720.jpg -F filter=mean -F 'params={"kernel_size":4}'); log "  $(body)"
check F-11 "parámetro fuera de regla (kernel par)" 400 "$c"
c=$(req POST /api/processing "$TA" -F file=@$DATA/escenario_1280x720.jpg -F filter=sharpen -F 'params={"strength":99}'); log "  $(body)"
check F-11 "parámetro fuera de rango" 400 "$c"
c=$(req POST /api/processing "$TA" -F file=@$DATA/escenario_1280x720.jpg -F filter=mean -F 'params={"hack":1}'); log "  $(body)"
check F-11 "parámetro no permitido" 400 "$c"
check F-11 "servicio continúa (health)" 200 "$(req GET /api/health '')"

# ---------- F-04/F-05 Seis filtros ----------
log "\n[F-05] Seis filtros con imagen representativa (usuario A)"
for f in mean sharpen laplacian sobel emboss ups_brand; do
  c=$(req POST /api/processing "$TA" -F file=@$DATA/escenario_1280x720.jpg -F filter=$f); eval "RID_$f=\$(body | json requestId)"
  check F-05 "$f aceptado" 202 "$c"
done
for f in mean sharpen laplacian sobel emboss ups_brand; do
  eval "R=\$RID_$f"
  st=$(wait_done "$TA" "$R")
  req GET /api/processing/$R "$TA" >/dev/null
  log "  $f -> $st · gpu=$(body | json gpuMetrics.gpuName) block=$(body | json gpuMetrics.block) grid=$(body | json gpuMetrics.grid) hilos=$(body | json gpuMetrics.threadsTotal) gpu_ms=$(body | json gpuMetrics.gpuTime) total_ms=$(body | json timings.totalMs) id=$R"
  check F-05 "$f completado" COMPLETED "$st"
done

# ---------- F-12 duplicados ----------
log "\n[F-12] Prevención de envío duplicado (Idempotency-Key)"
K="dup-$RUN"
c1=$(req POST /api/processing "$TA" -H "Idempotency-Key: $K" -F file=@$DATA/escenario_1280x720.jpg -F filter=mean); r1=$(body | json requestId)
c2=$(req POST /api/processing "$TA" -H "Idempotency-Key: $K" -F file=@$DATA/escenario_1280x720.jpg -F filter=mean); r2=$(body | json requestId); d2=$(body | json duplicate)
check F-12 "primer envío aceptado" 202 "$c1"
check F-12 "segundo envío detectado como duplicado" 200 "$c2"
check F-12 "mismo requestId" "$r1" "$r2"

# ---------- F-13 Aislamiento ----------
log "\n[F-13] Aislamiento: A y B envían imágenes distintas simultáneamente"
FA=$(mktemp); FB=$(mktemp)
curl -s -H "Authorization: Bearer $TA" -F file=@$DATA/escenario_1280x720.jpg -F filter=sobel $BASE/api/processing > $FA &
curl -s -H "Authorization: Bearer $TB" -F file=@$DATA/pequena_5x5.png -F filter=laplacian $BASE/api/processing > $FB &
wait
RA=$(json requestId < $FA); RB=$(json requestId < $FB)
log "  A envió $RA (1280x720, sobel) · B envió $RB (5x5, laplacian) en paralelo"
sa=$(wait_done "$TA" "$RA"); sb=$(wait_done "$TB" "$RB")
req GET /api/processing/$RA "$TA" >/dev/null; wa=$(body | json width); oa=$(body | json userId)
req GET /api/processing/$RB "$TB" >/dev/null; wb=$(body | json width); ob=$(body | json userId)
check F-13 "A recibe su resultado" COMPLETED "$sa"
check F-13 "B recibe su resultado" COMPLETED "$sb"
check F-13 "resultado de A es de A (1280 px)" "$UA|1280" "$oa|$wa"
check F-13 "resultado de B es de B (5 px)" "$UB|5" "$ob|$wb"
check F-13 "B no puede ver la solicitud de A" 403 "$(req GET /api/processing/$RA "$TB")"

# ---------- F-04/F-14/F-16 Publicar, permisos y social ----------
log "\n[F-04/F-14/F-16] Publicación, permisos sobre posts, likes y comentarios"
c=$(req POST /api/posts "$TA" -H "Content-Type: application/json" -d "{\"requestId\":\"$RID_ups_brand\",\"caption\":\"Efecto UPS desde prueba\"}"); PID=$(body | json id); IMG=$(body | json imageUrl)
check F-04 "A publica su resultado UPS" 201 "$c"
check F-04 "imagen pública descargable" 200 "$(curl -s -o /dev/null -w '%{http_code}' "$IMG")"
check F-04 "aparece en el feed" "$PID" "$(req GET '/api/posts?limit=5' "$TB" >/dev/null; body | json 0.id)"
check F-14 "A no puede publicar dos veces" 409 "$(req POST /api/posts "$TA" -H 'Content-Type: application/json' -d "{\"requestId\":\"$RID_ups_brand\"}")"
check F-14 "B no puede publicar resultado de A" 403 "$(req POST /api/posts "$TB" -H 'Content-Type: application/json' -d "{\"requestId\":\"$RID_mean\"}")"
check F-14 "B no puede editar post de A" 403 "$(req PATCH /api/posts/$PID "$TB" -H 'Content-Type: application/json' -d '{"caption":"hack"}')"
check F-14 "B no puede eliminar post de A" 403 "$(req DELETE /api/posts/$PID "$TB")"
check F-14 "A sí puede editar su post" 200 "$(req PATCH /api/posts/$PID "$TA" -H 'Content-Type: application/json' -d '{"caption":"Editado por el dueño"}')"
c=$(req PUT /api/posts/$PID/like "$TB"); check F-16 "B da like" "200|1" "$c|$(body | json likeCount)"
c=$(req PUT /api/posts/$PID/like "$TB"); check F-16 "like idempotente" "200|1" "$c|$(body | json likeCount)"
c=$(req POST /api/posts/$PID/comments "$TB" -H 'Content-Type: application/json' -d '{"content":"¡Excelente efecto UPS!"}'); CID=$(body | json id)
check F-16 "B comenta" 201 "$c"
check F-16 "A ve el comentario y el contador" "1|1" "$(req GET /api/posts/$PID "$TA" >/dev/null; body | json likeCount)|$(body | json commentCount)"
check F-16 "comentario vacío rechazado" 400 "$(req POST /api/posts/$PID/comments "$TB" -H 'Content-Type: application/json' -d '{"content":"   "}')"
check F-16 "dueño del post puede borrar comentario ajeno" 204 "$(req DELETE /api/comments/$CID "$TA")"
log "  (Tiempo real: ver GET /api/events en la APK con dos sesiones abiertas — evidencia en video/capturas)"

# ---------- F-17 Historial y métricas ----------
log "\n[F-17] Historial y métricas del usuario autenticado"
req GET '/api/processing?limit=50' "$TA" >/dev/null
n=$(body | python3 -c "import sys,json;d=json.load(sys.stdin);print(sum(1 for r in d if r['userId']=='$UA'))")
tot=$(body | python3 -c "import sys,json;print(len(json.load(sys.stdin)))")
check F-17 "historial de A contiene solo solicitudes de A" "$tot" "$n"
body | python3 -c "
import sys,json
for r in json.load(sys.stdin)[:10]:
    m=r.get('gpuMetrics') or {}
    print(f\"  {r['requestId']} {r['filter']:10s} {r['status']:10s} block={m.get('block')} grid={m.get('grid')} hilos={m.get('threadsTotal')} gpu_ms={m.get('gpuTime')} err={(r.get('error') or {}).get('code')}\")" | tee -a "$OUT"

# ---------- F-18 Recuperación ----------
if [ -n "${GPU_STOP_CMD:-}" ]; then
  log "\n[F-18] Recuperación tras fallo del servicio GPU"
  eval "$GPU_STOP_CMD" >/dev/null; sleep 2
  c=$(req POST /api/processing "$TA" -F file=@$DATA/escenario_1280x720.jpg -F filter=mean); RF=$(body | json requestId)
  sf=$(wait_done "$TA" "$RF"); req GET /api/processing/$RF "$TA" >/dev/null; ef=$(body | json error.code)
  check F-18 "solicitud con GPU caída queda FAILED (no exitosa)" FAILED "$sf"
  log "  error registrado: $ef"
  eval "$GPU_START_CMD" >/dev/null; sleep 8
  c=$(req POST /api/processing "$TA" -F file=@$DATA/escenario_1280x720.jpg -F filter=mean); RR=$(body | json requestId)
  check F-18 "solicitud válida posterior se completa" COMPLETED "$(wait_done "$TA" "$RR")"
else
  log "\n[F-18] (omitida: defina GPU_STOP_CMD y GPU_START_CMD para ejecutarla)"
fi

log "\n===== RESUMEN: $PASS PASS · $FAIL FAIL · evidencia: $OUT ====="
log "Usuarios de prueba: A=$EA ($UA)  B=$EB ($UB)  post=$PID"
