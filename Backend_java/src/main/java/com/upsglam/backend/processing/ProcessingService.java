package com.upsglam.backend.processing;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.upsglam.backend.common.ApiException;
import com.upsglam.backend.common.Rows;
import com.upsglam.backend.config.AppProperties;
import com.upsglam.backend.events.EventBus;
import com.upsglam.backend.filters.FilterService;
import com.upsglam.backend.storage.StorageClient;
import io.r2dbc.spi.Row;
import jakarta.annotation.PostConstruct;
import jakarta.annotation.PreDestroy;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.boot.context.event.ApplicationReadyEvent;
import org.springframework.context.event.EventListener;
import org.springframework.dao.DataIntegrityViolationException;
import org.springframework.http.HttpStatus;
import org.springframework.r2dbc.core.DatabaseClient;
import org.springframework.stereotype.Service;
import reactor.core.Disposable;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;
import reactor.core.publisher.Sinks;
import reactor.core.scheduler.Schedulers;

import java.util.*;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;

/**
 * Orquesta una solicitud de procesamiento:
 *   validar -> registrar (PENDING) -> subir original a Storage -> encolar -> [worker] enviar a GPU
 *   -> subir resultado -> persistir métricas -> COMPLETED / FAILED / REJECTED.
 *
 * POLÍTICA DE ATENCIÓN DE SOLICITUDES SIMULTÁNEAS (backend):
 *   - Cola FIFO acotada en memoria (PROCESSING_QUEUE_CAPACITY).
 *   - Como máximo PROCESSING_MAX_CONCURRENT solicitudes enviadas a la vez al servicio GPU
 *     (Flux.flatMap con concurrencia limitada; ningún hilo queda bloqueado esperando).
 *   - Si la cola está llena: rechazo controlado HTTP 429 (QUEUE_FULL), la solicitud queda
 *     registrada como REJECTED (métricas GPU = no disponibles).
 *   - El servicio GPU puede, a su vez, serializar los kernels sobre un único contexto CUDA;
 *     "atender concurrentemente" no implica kernels simultáneos (ver docs).
 */
@Service
public class ProcessingService {
    private static final Logger log = LoggerFactory.getLogger(ProcessingService.class);

    private final DatabaseClient db;
    private final FilterService filters;
    private final ImageValidator validator;
    private final StorageClient storage;
    private final GpuClient gpu;
    private final EventBus bus;
    private final ObjectMapper om;
    private final AppProperties.Processing cfg;

    private final Sinks.Many<Job> queue;
    private final AtomicInteger queued = new AtomicInteger();
    private final AtomicInteger inFlight = new AtomicInteger();
    private final AtomicLong completed = new AtomicLong();
    private final AtomicLong failed = new AtomicLong();
    private final AtomicLong rejected = new AtomicLong();
    private Disposable worker;

    record Job(UUID requestId, UUID userId, String filter, String paramsJson, byte[] data,
               ImageValidator.ImageInfo info) {}

    public ProcessingService(DatabaseClient db, FilterService filters, ImageValidator validator,
                             StorageClient storage, GpuClient gpu, EventBus bus, ObjectMapper om, AppProperties props) {
        this.db = db; this.filters = filters; this.validator = validator; this.storage = storage;
        this.gpu = gpu; this.bus = bus; this.om = om; this.cfg = props.processing();
        this.queue = Sinks.many().unicast().onBackpressureBuffer(new ArrayBlockingQueue<>(Math.max(1, cfg.queueCapacity())));
    }

    @PostConstruct
    void startWorker() {
        worker = queue.asFlux()
                .flatMap(job -> run(job).onErrorResume(e -> {
                    log.error("PROCESS requestId={} error inesperado en worker", job.requestId(), e);
                    return finishFailed(job, "INTERNAL_ERROR", "Error interno al procesar", null, null);
                }), Math.max(1, cfg.maxConcurrent()))
                .subscribe();
        log.info("Cola de procesamiento iniciada: maxConcurrent={} queueCapacity={}", cfg.maxConcurrent(), cfg.queueCapacity());
    }

    @PreDestroy
    void stop() { if (worker != null) worker.dispose(); }

    /** Al reiniciar, las solicitudes que quedaron en curso se marcan como fallidas (no se presentan como exitosas). */
    @EventListener(ApplicationReadyEvent.class)
    public void markStale() {
        db.sql("update processing_requests set status='FAILED', error_code='BACKEND_RESTART', " +
                        "error_message='El backend se reinició antes de completar la solicitud', finished_at=now() " +
                        "where status in ('PENDING','PROCESSING')")
                .fetch().rowsUpdated()
                .subscribe(n -> { if (n > 0) log.warn("{} solicitudes en curso marcadas como FAILED por reinicio", n); },
                        e -> log.warn("No se pudo limpiar solicitudes pendientes: {}", e.toString()));
    }

    public Map<String, Object> queueStatus() {
        var m = new LinkedHashMap<String, Object>();
        m.put("policy", "BOUNDED_QUEUE_WITH_REJECTION");
        m.put("maxConcurrent", cfg.maxConcurrent());
        m.put("queueCapacity", cfg.queueCapacity());
        m.put("queued", queued.get());
        m.put("inFlight", inFlight.get());
        m.put("completedSinceStart", completed.get());
        m.put("failedSinceStart", failed.get());
        m.put("rejectedSinceStart", rejected.get());
        return m;
    }

    public record SubmitResult(HttpStatus status, Map<String, Object> body) {}

    // ------------------------------------------------------------------ envío

    public Mono<SubmitResult> submit(UUID userId, byte[] data, String filterCode, String paramsRaw, String clientKey) {
        final String key = clientKey == null || clientKey.isBlank() ? null : clientKey.trim();
        if (key != null && key.length() > 100) {
            return Mono.error(ApiException.badRequest("INVALID_IDEMPOTENCY_KEY", "Idempotency-Key demasiado larga"));
        }
        // 1) Idempotencia: si el mismo cliente reenvía la misma clave, devolvemos la solicitud existente.
        Mono<Optional<UUID>> existing = key == null ? Mono.just(Optional.empty())
                : db.sql("select id from processing_requests where user_id=:u and client_key=:k")
                .bind("u", userId).bind("k", key).map((r, m) -> r.get("id", UUID.class)).one()
                .map(Optional::of).defaultIfEmpty(Optional.empty());

        return existing.flatMap(ex -> {
            if (ex.isPresent()) {
                log.info("PROCESS requestId={} user={} duplicado detectado por Idempotency-Key", ex.get(), userId);
                return get(userId, ex.get()).map(b -> new SubmitResult(HttpStatus.OK, withDuplicate(b)));
            }
            return validateAll(data, filterCode, paramsRaw)
                    .flatMap(v -> createAndEnqueue(userId, data, v.getT1(), v.getT2(), key));
        });
    }

    private Map<String, Object> withDuplicate(Map<String, Object> b) {
        var m = new LinkedHashMap<>(b);
        m.put("duplicate", true);
        return m;
    }

    private Mono<reactor.util.function.Tuple2<ImageValidator.ImageInfo, ValidatedFilter>> validateAll(
            byte[] data, String filterCode, String paramsRaw) {
        if (filterCode == null || filterCode.isBlank()) {
            return Mono.error(ApiException.badRequest("MISSING_FILTER", "Debe indicar el filtro (campo 'filter')"));
        }
        JsonNode params;
        try {
            params = paramsRaw == null || paramsRaw.isBlank() ? om.createObjectNode() : om.readTree(paramsRaw);
        } catch (Exception e) {
            return Mono.error(ApiException.badRequest("INVALID_PARAMS", "El campo 'params' no es JSON válido"));
        }
        final JsonNode givenParams = params;
        Mono<ValidatedFilter> vf = filters.get(filterCode.trim())
                .map(f -> new ValidatedFilter(f.code(), filters.validateParams(f, givenParams).toString()));
        // ImageIO es bloqueante -> se ejecuta fuera del event loop
        Mono<ImageValidator.ImageInfo> vi = Mono.fromCallable(() -> validator.validate(data))
                .subscribeOn(Schedulers.boundedElastic());
        return vf.flatMap(f -> vi.map(i -> reactor.util.function.Tuples.of(i, f)));
    }

    record ValidatedFilter(String code, String paramsJson) {}

    private Mono<SubmitResult> createAndEnqueue(UUID userId, byte[] data, ImageValidator.ImageInfo info,
                                                ValidatedFilter f, String key) {
        UUID id = UUID.randomUUID();
        String originalPath = userId + "/" + id + "/original." + info.ext();
        var insert = db.sql("insert into processing_requests(id,user_id,filter_code,params,status,client_key,original_mime,original_bytes,width,height,created_at) " +
                        "values(:id,:u,:f,cast(:p as jsonb),'PENDING',:k,:mime,:bytes,:w,:h,clock_timestamp())")
                .bind("id", id).bind("u", userId).bind("f", f.code()).bind("p", f.paramsJson())
                .bind("mime", info.mime()).bind("bytes", info.bytes()).bind("w", info.width()).bind("h", info.height());
        insert = key == null ? insert.bindNull("k", String.class) : insert.bind("k", key);

        return insert.fetch().rowsUpdated()
                .onErrorResume(DataIntegrityViolationException.class, e -> key == null ? Mono.<Long>error(e) : Mono.just(-1L))
                .flatMap(n -> {
                    if (n == -1L) { // carrera con la misma Idempotency-Key
                        return db.sql("select id from processing_requests where user_id=:u and client_key=:k")
                                .bind("u", userId).bind("k", key).map((r, m) -> r.get("id", UUID.class)).one()
                                .flatMap(eid -> get(userId, eid)).map(b -> new SubmitResult(HttpStatus.OK, withDuplicate(b)));
                    }
                    log.info("PROCESS requestId={} user={} filter={} params={} size={}x{} bytes={} estado=PENDING",
                            id, userId, f.code(), f.paramsJson(), info.width(), info.height(), info.bytes());
                    return storage.upload(storage.privateBucket(), originalPath, data, info.mime())
                            .then(db.sql("update processing_requests set original_path=:p where id=:id")
                                    .bind("p", originalPath).bind("id", id).fetch().rowsUpdated())
                            .onErrorResume(e -> markFailedBeforeLaunch(id, f.code(), "FAILED", "STORAGE_ERROR",
                                    "No se pudo guardar la imagen original").then(Mono.<Long>error(e)))
                            .then(Mono.defer(() -> enqueue(new Job(id, userId, f.code(), f.paramsJson(), data, info))));
                });
    }

    private Mono<SubmitResult> enqueue(Job job) {
        // queued_at se registra ANTES de entregar el trabajo al worker para que
        // queue_wait = started_at - queued_at nunca sea negativo.
        return db.sql("update processing_requests set queued_at=clock_timestamp() where id=:id")
                .bind("id", job.requestId()).fetch().rowsUpdated()
                .then(Mono.defer(() -> {
                    boolean accepted;
                    synchronized (this) {
                        if (queued.get() >= cfg.queueCapacity()) {
                            accepted = false;
                        } else {
                            queued.incrementAndGet();
                            accepted = queue.tryEmitNext(job).isSuccess();
                            if (!accepted) queued.decrementAndGet();
                        }
                    }
                    if (accepted) {
                        return Mono.just(new SubmitResult(HttpStatus.ACCEPTED, Map.of(
                                "requestId", job.requestId(), "status", "PENDING",
                                "statusUrl", "/api/processing/" + job.requestId(),
                                "queuePosition", queued.get())));
                    }
                    rejected.incrementAndGet();
                    log.warn("PROCESS requestId={} user={} estado=REJECTED motivo=QUEUE_FULL queued={} inFlight={}",
                            job.requestId(), job.userId(), queued.get(), inFlight.get());
                    return markFailedBeforeLaunch(job.requestId(), job.filter(), "REJECTED", "QUEUE_FULL",
                            "Capacidad de procesamiento alcanzada (" + cfg.queueCapacity() + " en cola). Intente nuevamente en unos segundos.")
                            .then(Mono.fromRunnable(() -> bus.publishTo(job.userId(), "PROCESSING_UPDATED",
                                    Map.of("requestId", job.requestId(), "status", "REJECTED"))))
                            .then(Mono.just(new SubmitResult(HttpStatus.TOO_MANY_REQUESTS, Map.of(
                                    "requestId", job.requestId(), "status", "REJECTED", "code", "QUEUE_FULL",
                                    "message", "Capacidad de procesamiento alcanzada. Intente nuevamente en unos segundos.",
                                    "retryAfterSeconds", 5))));
                }));
    }

    // ------------------------------------------------------------------ worker

    private Mono<Void> run(Job job) {
        queued.decrementAndGet();
        inFlight.incrementAndGet();
        return db.sql("update processing_requests set status='PROCESSING', started_at=clock_timestamp() where id=:id")
                .bind("id", job.requestId()).fetch().rowsUpdated()
                .doOnSuccess(x -> bus.publishTo(job.userId(), "PROCESSING_UPDATED",
                        Map.of("requestId", job.requestId(), "status", "PROCESSING")))
                .then(gpu.process(job.requestId(), job.userId(), job.filter(), job.paramsJson(), job.data(),
                        job.info().mime(), job.info().ext()))
                .flatMap(out -> out.ok() ? finishOk(job, out) : finishFromGpuError(job, out))
                .doFinally(s -> inFlight.decrementAndGet());
    }

    private Mono<Void> finishOk(Job job, GpuClient.GpuOutcome out) {
        JsonNode b = out.body();
        byte[] png;
        try {
            png = Base64.getDecoder().decode(b.path("result_png_base64").asText(""));
        } catch (IllegalArgumentException e) {
            png = new byte[0];
        }
        if (!ImageValidator.isPng(png)) {
            return finishFailed(job, "INVALID_GPU_RESULT", "El servicio GPU no devolvió un PNG válido", b, out.elapsedMs());
        }
        // Correspondencia solicitud-resultado: el servicio debe devolver el mismo request_id
        String echoed = b.path("request_id").asText("");
        if (!echoed.isEmpty() && !echoed.equals(job.requestId().toString())) {
            return finishFailed(job, "RESULT_MISMATCH", "El resultado no corresponde a la solicitud", b, out.elapsedMs());
        }
        String resultPath = job.userId() + "/" + job.requestId() + "/result.png";
        final byte[] result = png;
        return storage.upload(storage.privateBucket(), resultPath, result, "image/png")
                .then(insertMetrics(job, b, "COMPLETED"))
                .then(db.sql("update processing_requests set status='COMPLETED', result_path=:rp, finished_at=clock_timestamp(), " +
                                "gpu_service_ms=:g, total_ms=extract(epoch from (clock_timestamp()-created_at))*1000 where id=:id")
                        .bind("rp", resultPath).bind("g", out.elapsedMs()).bind("id", job.requestId())
                        .fetch().rowsUpdated())
                .doOnSuccess(x -> {
                    completed.incrementAndGet();
                    log.info("PROCESS requestId={} user={} filter={} estado=COMPLETED gpuServiceMs={} gpuTimeMs={} block={} grid={} threads={} gpu={}",
                            job.requestId(), job.userId(), job.filter(), String.format(Locale.ROOT, "%.1f", out.elapsedMs()),
                            b.path("gpu_time_ms").asText("NA"), b.path("block"), b.path("grid"),
                            b.path("threads_total").asText("NA"), b.path("gpu_name").asText("NA"));
                    bus.publishTo(job.userId(), "PROCESSING_UPDATED", Map.of("requestId", job.requestId(), "status", "COMPLETED"));
                })
                .then()
                .onErrorResume(e -> finishFailed(job, "STORAGE_ERROR", "No se pudo guardar el resultado", b, out.elapsedMs()));
    }

    private Mono<Void> finishFromGpuError(Job job, GpuClient.GpuOutcome out) {
        String code;
        String msg;
        if (out.httpStatus() == 0) {
            code = out.transportError();
            msg = "GPU_TIMEOUT".equals(code) ? "El servicio GPU excedió el tiempo máximo de respuesta"
                    : "No se pudo contactar al servicio GPU (" + code + ")";
        } else {
            JsonNode b = out.body();
            code = b != null && b.hasNonNull("error_code") ? b.get("error_code").asText() : "GPU_HTTP_" + out.httpStatus();
            msg = b != null && b.hasNonNull("message") ? b.get("message").asText() : "El servicio GPU respondió HTTP " + out.httpStatus();
        }
        boolean busy = out.httpStatus() == 503 || out.httpStatus() == 429;
        if (busy) return finishRejected(job, code, msg, out);
        return finishFailed(job, code, msg, out.body(), out.elapsedMs());
    }

    private Mono<Void> finishRejected(Job job, String code, String msg, GpuClient.GpuOutcome out) {
        rejected.incrementAndGet();
        log.warn("PROCESS requestId={} user={} estado=REJECTED code={} msg={}", job.requestId(), job.userId(), code, msg);
        return insertMetrics(job, out.body(), "REJECTED")
                .then(updateFinal(job.requestId(), "REJECTED", code, msg, out.elapsedMs()))
                .doOnSuccess(x -> bus.publishTo(job.userId(), "PROCESSING_UPDATED", Map.of("requestId", job.requestId(), "status", "REJECTED")))
                .then();
    }

    private Mono<Void> finishFailed(Job job, String code, String msg, JsonNode body, Double gpuMs) {
        failed.incrementAndGet();
        log.warn("PROCESS requestId={} user={} filter={} estado=FAILED code={} msg={}", job.requestId(), job.userId(), job.filter(), code, msg);
        return insertMetrics(job, body, "FAILED").onErrorResume(e -> Mono.empty())
                .then(updateFinal(job.requestId(), "FAILED", code, msg, gpuMs))
                .doOnSuccess(x -> bus.publishTo(job.userId(), "PROCESSING_UPDATED", Map.of("requestId", job.requestId(), "status", "FAILED")))
                .then();
    }

    private Mono<Long> updateFinal(UUID id, String status, String code, String msg, Double gpuMs) {
        var spec = db.sql("update processing_requests set status=cast(:s as processing_status), error_code=:c, error_message=:m, " +
                        "finished_at=clock_timestamp(), gpu_service_ms=:g, total_ms=extract(epoch from (clock_timestamp()-created_at))*1000 where id=:id")
                .bind("s", status).bind("c", code).bind("m", truncate(msg, 500)).bind("id", id);
        spec = gpuMs == null ? spec.bindNull("g", Double.class) : spec.bind("g", gpuMs);
        return spec.fetch().rowsUpdated();
    }

    /** Fallo antes de lanzar el kernel: métricas GPU = NULL (no disponibles), nunca valores inventados. */
    private Mono<Void> markFailedBeforeLaunch(UUID id, String filter, String status, String code, String msg) {
        if ("FAILED".equals(status)) failed.incrementAndGet();
        return updateFinal(id, status, code, msg, null)
                .then(db.sql("insert into gpu_metrics(request_id, filter_code, status) values(:id,:f,:s) on conflict do nothing")
                        .bind("id", id).bind("f", filter).bind("s", status).fetch().rowsUpdated())
                .then();
    }

    private Mono<Void> insertMetrics(Job job, JsonNode b, String status) {
        JsonNode body = b == null ? om.createObjectNode() : b;
        Integer[] block = dims(body.path("block"));
        Integer[] grid = dims(body.path("grid"));
        Long threads = body.hasNonNull("threads_total") ? body.get("threads_total").asLong() : null;
        Integer launches = body.hasNonNull("kernel_launches") ? body.get("kernel_launches").asInt() : null;
        if (threads != null && block[0] != null && grid[0] != null && (launches == null || launches <= 1)) {
            long expected = (long) nz(block[0]) * nz(block[1]) * nz(block[2]) * nz(grid[0]) * nz(grid[1]) * nz(grid[2]);
            if (expected != threads) {
                log.warn("METRICS requestId={} threads_total={} no coincide con bloque*grid={} -> se guarda NULL (ver raw)",
                        job.requestId(), threads, expected);
                threads = null;
            }
        }
        // copia "raw" sin la imagen base64 (evidencia de lo que reportó el servicio)
        var raw = body.deepCopy();
        if (raw.isObject()) ((com.fasterxml.jackson.databind.node.ObjectNode) raw).remove("result_png_base64");

        var spec = db.sql("insert into gpu_metrics(request_id,filter_code,image_width,image_height,block_x,block_y,block_z," +
                        "grid_x,grid_y,grid_z,threads_total,kernel_launches,gpu_time,gpu_time_unit,status,gpu_name,service_task_id,raw) " +
                        "values(:id,:f,:w,:h,:bx,:by,:bz,:gx,:gy,:gz,:t,:kl,:gt,'ms',:s,:gn,:tid,cast(:raw as jsonb)) " +
                        "on conflict (request_id) do update set status=excluded.status, raw=excluded.raw")
                .bind("id", job.requestId()).bind("f", job.filter()).bind("s", status).bind("raw", raw.toString());
        spec = bindInt(spec, "w", body.hasNonNull("width") ? body.get("width").asInt() : null);
        spec = bindInt(spec, "h", body.hasNonNull("height") ? body.get("height").asInt() : null);
        spec = bindInt(spec, "bx", block[0]); spec = bindInt(spec, "by", block[1]); spec = bindInt(spec, "bz", block[2]);
        spec = bindInt(spec, "gx", grid[0]); spec = bindInt(spec, "gy", grid[1]); spec = bindInt(spec, "gz", grid[2]);
        spec = threads == null ? spec.bindNull("t", Long.class) : spec.bind("t", threads);
        spec = bindInt(spec, "kl", launches);
        spec = body.hasNonNull("gpu_time_ms") ? spec.bind("gt", body.get("gpu_time_ms").asDouble()) : spec.bindNull("gt", Double.class);
        spec = body.hasNonNull("gpu_name") ? spec.bind("gn", body.get("gpu_name").asText()) : spec.bindNull("gn", String.class);
        spec = body.hasNonNull("task_id") ? spec.bind("tid", body.get("task_id").asText()) : spec.bindNull("tid", String.class);
        return spec.fetch().rowsUpdated().then();
    }

    private static DatabaseClient.GenericExecuteSpec bindInt(DatabaseClient.GenericExecuteSpec s, String n, Integer v) {
        return v == null ? s.bindNull(n, Integer.class) : s.bind(n, v);
    }

    private static int nz(Integer v) { return v == null ? 1 : v; }

    private static Integer[] dims(JsonNode arr) {
        Integer[] d = new Integer[3];
        if (arr != null && arr.isArray()) for (int i = 0; i < 3 && i < arr.size(); i++) d[i] = arr.get(i).asInt();
        else if (arr != null && arr.isObject()) {
            d[0] = arr.hasNonNull("x") ? arr.get("x").asInt() : null;
            d[1] = arr.hasNonNull("y") ? arr.get("y").asInt() : null;
            d[2] = arr.hasNonNull("z") ? arr.get("z").asInt() : null;
        }
        return d;
    }

    private static String truncate(String s, int n) { return s == null ? null : s.length() <= n ? s : s.substring(0, n); }

    // ------------------------------------------------------------------ consultas

    private static final String SELECT = """
            select r.id, r.user_id, r.filter_code, f.name as filter_name, r.params::text as params, r.status::text as status,
                   r.original_path, r.result_path, r.original_mime, r.original_bytes, r.width, r.height,
                   r.error_code, r.error_message, r.created_at, r.queued_at, r.started_at, r.finished_at,
                   r.gpu_service_ms, r.total_ms,
                   extract(epoch from (r.started_at - coalesce(r.queued_at, r.created_at)))*1000 as queue_wait_ms,
                   m.block_x, m.block_y, m.block_z, m.grid_x, m.grid_y, m.grid_z, m.threads_total, m.kernel_launches,
                   m.gpu_time, m.gpu_time_unit, m.gpu_name, m.status as metrics_status, m.service_task_id,
                   p.id as post_id
            from processing_requests r
            join filters f on f.code = r.filter_code
            left join gpu_metrics m on m.request_id = r.id
            left join posts p on p.request_id = r.id
            """;

    public Mono<Map<String, Object>> get(UUID userId, UUID id) {
        return db.sql(SELECT + " where r.id = :id").bind("id", id)
                .map((r, m) -> toMap(r)).one()
                .switchIfEmpty(Mono.error(ApiException.notFound("Solicitud no encontrada")))
                .flatMap(m -> {
                    if (!userId.equals(m.get("userId"))) return Mono.error(ApiException.forbidden("La solicitud pertenece a otro usuario"));
                    return withUrls(m);
                });
    }

    public Flux<Map<String, Object>> history(UUID userId, int limit, java.time.OffsetDateTime before) {
        var spec = db.sql(SELECT + " where r.user_id = :u and r.created_at < :b order by r.created_at desc limit :l")
                .bind("u", userId).bind("b", before == null ? java.time.OffsetDateTime.now().plusYears(1) : before)
                .bind("l", Math.min(Math.max(limit, 1), 100));
        return spec.map((r, m) -> toMap(r)).all().concatMap(this::withUrls);
    }

    private Mono<Map<String, Object>> withUrls(Map<String, Object> m) {
        String b = storage.privateBucket();
        Mono<String> o = storage.signedUrl(b, (String) m.get("originalPath")).defaultIfEmpty("");
        Mono<String> r = storage.signedUrl(b, (String) m.get("resultPath")).defaultIfEmpty("");
        return Mono.zip(o, r).map(t -> {
            m.put("originalUrl", t.getT1().isEmpty() ? null : t.getT1());
            m.put("resultUrl", t.getT2().isEmpty() ? null : t.getT2());
            return m;
        }).onErrorResume(e -> Mono.just(m));
    }

    private Map<String, Object> toMap(Row r) {
        var m = new LinkedHashMap<String, Object>();
        m.put("requestId", Rows.uuid(r, "id"));
        m.put("userId", Rows.uuid(r, "user_id"));
        m.put("filter", Rows.str(r, "filter_code"));
        m.put("filterName", Rows.str(r, "filter_name"));
        try { m.put("params", om.readTree(Rows.str(r, "params"))); } catch (Exception e) { m.put("params", null); }
        m.put("status", Rows.str(r, "status"));
        m.put("originalPath", Rows.str(r, "original_path"));
        m.put("resultPath", Rows.str(r, "result_path"));
        m.put("mime", Rows.str(r, "original_mime"));
        m.put("bytes", Rows.integer(r, "original_bytes"));
        m.put("width", Rows.integer(r, "width"));
        m.put("height", Rows.integer(r, "height"));
        String ec = Rows.str(r, "error_code");
        m.put("error", ec == null ? null : Map.of("code", ec, "message", String.valueOf(Rows.str(r, "error_message"))));
        var t = new LinkedHashMap<String, Object>();
        t.put("createdAt", Rows.ts(r, "created_at"));
        t.put("queuedAt", Rows.ts(r, "queued_at"));
        t.put("startedAt", Rows.ts(r, "started_at"));
        t.put("finishedAt", Rows.ts(r, "finished_at"));
        t.put("queueWaitMs", Rows.dbl(r, "queue_wait_ms"));
        t.put("gpuServiceMs", Rows.dbl(r, "gpu_service_ms"));
        t.put("totalMs", Rows.dbl(r, "total_ms"));
        m.put("timings", t);
        String ms = Rows.str(r, "metrics_status");
        if (ms != null) {
            var g = new LinkedHashMap<String, Object>();
            g.put("status", ms);
            g.put("block", Rows.integer(r, "block_x") == null ? null : List.of(Rows.integer(r, "block_x"), nz(Rows.integer(r, "block_y")), nz(Rows.integer(r, "block_z"))));
            g.put("grid", Rows.integer(r, "grid_x") == null ? null : List.of(Rows.integer(r, "grid_x"), nz(Rows.integer(r, "grid_y")), nz(Rows.integer(r, "grid_z"))));
            g.put("threadsTotal", Rows.lng(r, "threads_total"));
            g.put("kernelLaunches", Rows.integer(r, "kernel_launches"));
            g.put("gpuTime", Rows.dbl(r, "gpu_time"));
            g.put("gpuTimeUnit", Rows.str(r, "gpu_time_unit"));
            g.put("gpuName", Rows.str(r, "gpu_name"));
            g.put("serviceTaskId", Rows.str(r, "service_task_id"));
            m.put("gpuMetrics", g);
        } else m.put("gpuMetrics", null);
        m.put("postId", Rows.uuid(r, "post_id"));
        return m;
    }
}
