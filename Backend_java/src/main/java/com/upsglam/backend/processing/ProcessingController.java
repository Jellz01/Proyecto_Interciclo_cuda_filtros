package com.upsglam.backend.processing;

import com.upsglam.backend.common.ApiException;
import com.upsglam.backend.common.CurrentUser;
import org.springframework.core.io.buffer.DataBufferUtils;
import org.springframework.http.ResponseEntity;
import org.springframework.http.codec.multipart.FilePart;
import org.springframework.http.codec.multipart.FormFieldPart;
import org.springframework.http.codec.multipart.Part;
import org.springframework.util.MultiValueMap;
import org.springframework.web.bind.annotation.*;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;

import java.time.OffsetDateTime;
import java.util.Map;
import java.util.UUID;

@RestController
@RequestMapping("/api")
public class ProcessingController {
    private final ProcessingService service;
    private final GpuClient gpu;

    public ProcessingController(ProcessingService service, GpuClient gpu) {
        this.service = service;
        this.gpu = gpu;
    }

    /**
     * multipart/form-data: file (PNG/JPEG), filter (código), params (JSON opcional).
     * Header opcional Idempotency-Key: evita duplicados por doble toque o reintentos.
     * Respuestas: 202 aceptada (PENDING) · 200 duplicado · 400/413/415/422 entrada inválida · 429 cola llena.
     */
    @PostMapping(value = "/processing", consumes = "multipart/form-data")
    public Mono<ResponseEntity<Map<String, Object>>> submit(@RequestBody Mono<MultiValueMap<String, Part>> form,
                                                            @RequestHeader(value = "Idempotency-Key", required = false) String key) {
        return CurrentUser.get().flatMap(u -> form.flatMap(parts -> {
            Part file = parts.getFirst("file");
            if (!(file instanceof FilePart fp)) {
                return Mono.error(ApiException.badRequest("MISSING_FILE", "Debe adjuntar la imagen en el campo 'file'"));
            }
            String filter = field(parts.getFirst("filter"));
            String params = field(parts.getFirst("params"));
            return DataBufferUtils.join(fp.content()).map(buf -> {
                        byte[] bytes = new byte[buf.readableByteCount()];
                        buf.read(bytes);
                        DataBufferUtils.release(buf);
                        return bytes;
                    }).defaultIfEmpty(new byte[0])
                    .flatMap(bytes -> service.submit(u.id(), bytes, filter, params, key))
                    .map(r -> ResponseEntity.status(r.status()).body(r.body()));
        }));
    }

    private static String field(Part p) { return p instanceof FormFieldPart f ? f.value() : null; }

    @GetMapping("/processing/{id}")
    public Mono<Map<String, Object>> get(@PathVariable UUID id) {
        return CurrentUser.get().flatMap(u -> service.get(u.id(), id));
    }

    /** Historial del usuario autenticado (originales, resultados, filtros, estados, métricas). */
    @GetMapping("/processing")
    public Flux<Map<String, Object>> history(@RequestParam(defaultValue = "20") int limit,
                                             @RequestParam(required = false) OffsetDateTime before) {
        return CurrentUser.get().flatMapMany(u -> service.history(u.id(), limit, before));
    }

    /** Estado de la cola del backend y salud del servicio GPU (para pruebas de carga y diagnóstico). */
    @GetMapping("/system/status")
    public Mono<Map<String, Object>> status() {
        return gpu.health().map(h -> Map.<String, Object>of("queue", service.queueStatus(), "gpuService", h));
    }
}
