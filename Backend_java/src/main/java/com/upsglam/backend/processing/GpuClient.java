package com.upsglam.backend.processing;

import com.fasterxml.jackson.core.StreamReadConstraints;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.upsglam.backend.config.AppProperties;
import io.netty.handler.timeout.ReadTimeoutException;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.core.io.ByteArrayResource;
import org.springframework.http.MediaType;
import org.springframework.http.client.MultipartBodyBuilder;
import org.springframework.stereotype.Component;
import org.springframework.web.reactive.function.BodyInserters;
import org.springframework.web.reactive.function.client.WebClient;
import org.springframework.web.reactive.function.client.WebClientRequestException;
import reactor.core.publisher.Mono;

import java.time.Duration;
import java.util.UUID;
import java.util.concurrent.TimeoutException;

/**
 * Cliente no bloqueante del servicio PyCUDA (contrato en docs/GPU_SERVICE_CONTRACT.md).
 * Nunca propaga excepciones: siempre devuelve un GpuOutcome (éxito o fallo clasificado),
 * para que la cola del backend continúe atendiendo las siguientes solicitudes.
 */
@Component
public class GpuClient {
    private final WebClient http;
    private final ObjectMapper om;
    private final AppProperties.Gpu cfg;

    public GpuClient(@Qualifier("gpuWebClient") WebClient http, ObjectMapper om, AppProperties props) {
        this.http = http;
        // Copia propia del ObjectMapper: el PNG en base64 de una foto grande (p. ej. 12 MP con
        // nitidez) supera el límite por defecto de Jackson de 20 M caracteres por texto.
        this.om = om.copy();
        this.om.getFactory().setStreamReadConstraints(
                StreamReadConstraints.builder().maxStringLength(100_000_000).build());
        this.cfg = props.gpu();
    }

    /** httpStatus = 0 cuando no hubo respuesta HTTP (red/timeout). */
    public record GpuOutcome(int httpStatus, JsonNode body, double elapsedMs, String transportError) {
        public boolean ok() { return httpStatus == 200 && body != null && "COMPLETED".equalsIgnoreCase(body.path("status").asText()); }
    }

    public Mono<GpuOutcome> process(UUID requestId, UUID userId, String filter, String paramsJson,
                                    byte[] image, String mime, String ext) {
        var mb = new MultipartBodyBuilder();
        mb.part("file", new ByteArrayResource(image) {
            @Override public String getFilename() { return "original." + ext; }
        }).contentType(MediaType.parseMediaType(mime));
        mb.part("filter", filter);
        mb.part("params", paramsJson);
        mb.part("request_id", requestId.toString());
        mb.part("user_id", userId.toString());

        long t0 = System.nanoTime();
        return http.post().uri("/process")
                .header("X-Request-Id", requestId.toString())
                .contentType(MediaType.MULTIPART_FORM_DATA)
                .body(BodyInserters.fromMultipartData(mb.build()))
                .exchangeToMono(r -> r.bodyToMono(String.class).defaultIfEmpty("")
                        .map(s -> new GpuOutcome(r.statusCode().value(), parse(s), ms(t0), null)))
                .timeout(Duration.ofSeconds(cfg.timeoutSeconds() + 5))
                .onErrorResume(e -> Mono.just(new GpuOutcome(0, null, ms(t0), classify(e))));
    }

    public Mono<JsonNode> health() {
        return http.get().uri("/health").retrieve().bodyToMono(JsonNode.class)
                .timeout(Duration.ofSeconds(5))
                .onErrorResume(e -> Mono.just(om.createObjectNode().put("status", "UNREACHABLE").put("error", e.toString())));
    }

    private JsonNode parse(String s) {
        try { return s.isBlank() ? null : om.readTree(s); } catch (Exception e) { return om.createObjectNode().put("raw", s.length() > 500 ? s.substring(0, 500) : s); }
    }

    private static double ms(long t0) { return (System.nanoTime() - t0) / 1_000_000.0; }

    private static String classify(Throwable e) {
        Throwable c = e;
        while (c != null) {
            if (c instanceof TimeoutException || c instanceof ReadTimeoutException) return "GPU_TIMEOUT";
            if (c instanceof java.net.ConnectException || c instanceof java.net.UnknownHostException) return "GPU_SERVICE_UNAVAILABLE";
            c = c.getCause();
        }
        if (e instanceof WebClientRequestException) return "GPU_SERVICE_UNAVAILABLE";
        return "GPU_CLIENT_ERROR";
    }
}
