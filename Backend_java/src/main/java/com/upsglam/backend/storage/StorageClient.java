package com.upsglam.backend.storage;

import com.fasterxml.jackson.databind.JsonNode;
import com.upsglam.backend.common.ApiException;
import com.upsglam.backend.config.AppProperties;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.stereotype.Component;
import org.springframework.web.reactive.function.client.WebClient;
import reactor.core.publisher.Mono;

import java.util.List;
import java.util.Map;

/**
 * Cliente no bloqueante de Supabase Storage (REST) con la service_role key (solo servidor).
 * Rutas siempre prefijadas por el id del usuario -> un usuario nunca escribe/borra rutas ajenas.
 * Subidas con x-upsert=false -> no se sobrescriben objetos existentes.
 */
@Component
public class StorageClient {
    private static final Logger log = LoggerFactory.getLogger(StorageClient.class);
    private final WebClient http;
    private final AppProperties.Supabase sb;

    public StorageClient(@Qualifier("supabaseWebClient") WebClient http, AppProperties props) {
        this.http = http;
        this.sb = props.supabase();
    }

    public String privateBucket() { return sb.privateBucket(); }
    public String publicBucket() { return sb.publicBucket(); }

    /**
     * Claves legacy (JWT "eyJ...") van en apikey + Authorization Bearer.
     * Claves nuevas (sb_secret_...) NO son JWT: solo se envían en el header apikey.
     */
    private <S extends WebClient.RequestHeadersSpec<?>> S auth(S spec) {
        spec.header("apikey", sb.serviceRoleKey());
        if (sb.serviceRoleKey() != null && sb.serviceRoleKey().startsWith("eyJ")) {
            spec.header("Authorization", "Bearer " + sb.serviceRoleKey());
        }
        return spec;
    }

    public Mono<String> upload(String bucket, String path, byte[] data, String contentType) {
        return auth(http.post().uri(sb.storageUrl() + "/object/" + bucket + "/" + path))
                .header("x-upsert", "false")
                .header("cache-control", "3600")
                .contentType(MediaType.parseMediaType(contentType))
                .bodyValue(data)
                .exchangeToMono(r -> r.statusCode().is2xxSuccessful()
                        ? r.releaseBody().thenReturn(path)
                        : r.bodyToMono(String.class).defaultIfEmpty("").flatMap(b -> Mono.<String>error(storageError("upload", path, r.statusCode().value(), b))));
    }

    public Mono<byte[]> download(String bucket, String path) {
        return auth(http.get().uri(sb.storageUrl() + "/object/" + bucket + "/" + path))
                .exchangeToMono(r -> r.statusCode().is2xxSuccessful()
                        ? r.bodyToMono(byte[].class)
                        : r.bodyToMono(String.class).defaultIfEmpty("").flatMap(b -> Mono.<byte[]>error(storageError("download", path, r.statusCode().value(), b))));
    }

    /** URL firmada temporal para recursos privados (originales y resultados). */
    public Mono<String> signedUrl(String bucket, String path) {
        if (path == null) return Mono.empty();
        return auth(http.post().uri(sb.storageUrl() + "/object/sign/" + bucket + "/" + path))
                .contentType(MediaType.APPLICATION_JSON)
                .bodyValue(Map.of("expiresIn", sb.signedUrlSeconds()))
                .exchangeToMono(r -> r.statusCode().is2xxSuccessful()
                        ? r.bodyToMono(JsonNode.class).map(j -> sb.storageUrl() + j.path("signedURL").asText())
                        : r.bodyToMono(String.class).defaultIfEmpty("").flatMap(b -> Mono.<String>error(storageError("sign", path, r.statusCode().value(), b))));
    }

    /** URL pública (bucket público de publicaciones). */
    public String publicUrl(String path) {
        return sb.storageUrl() + "/object/public/" + sb.publicBucket() + "/" + path;
    }

    public Mono<Void> copy(String fromBucket, String fromPath, String toBucket, String toPath) {
        return auth(http.post().uri(sb.storageUrl() + "/object/copy"))
                .contentType(MediaType.APPLICATION_JSON)
                .bodyValue(Map.of("bucketId", fromBucket, "sourceKey", fromPath,
                        "destinationBucket", toBucket, "destinationKey", toPath))
                .exchangeToMono(r -> r.statusCode().is2xxSuccessful()
                        ? r.releaseBody()
                        : r.bodyToMono(String.class).defaultIfEmpty("").flatMap(b -> Mono.<Void>error(storageError("copy", fromPath, r.statusCode().value(), b))));
    }

    /** Borrado best-effort (no rompe el flujo principal si falla, solo registra). */
    public Mono<Void> delete(String bucket, List<String> paths) {
        if (paths.isEmpty()) return Mono.empty();
        return auth(http.method(org.springframework.http.HttpMethod.DELETE).uri(sb.storageUrl() + "/object/" + bucket))
                .contentType(MediaType.APPLICATION_JSON)
                .bodyValue(Map.of("prefixes", paths))
                .exchangeToMono(r -> r.releaseBody())
                .onErrorResume(e -> { log.warn("STORAGE delete falló bucket={} paths={} err={}", bucket, paths, e.toString()); return Mono.empty(); });
    }

    private ApiException storageError(String op, String path, int status, String body) {
        log.error("STORAGE {} falló path={} status={} body={}", op, path, status, body);
        return new ApiException(HttpStatus.BAD_GATEWAY, "STORAGE_ERROR",
                "Error de Supabase Storage (" + op + ", HTTP " + status + ")");
    }
}
