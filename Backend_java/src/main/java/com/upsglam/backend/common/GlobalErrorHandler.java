package com.upsglam.backend.common;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.core.io.buffer.DataBufferLimitException;
import org.springframework.dao.DataIntegrityViolationException;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.ExceptionHandler;
import org.springframework.web.bind.annotation.RestControllerAdvice;
import org.springframework.web.bind.support.WebExchangeBindException;
import org.springframework.web.server.ServerWebExchange;
import org.springframework.web.server.ServerWebInputException;

import java.time.OffsetDateTime;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.stream.Collectors;

/** Respuestas de error uniformes: {timestamp,status,code,message,path,details}. */
@RestControllerAdvice
public class GlobalErrorHandler {
    private static final Logger log = LoggerFactory.getLogger(GlobalErrorHandler.class);

    public static Map<String, Object> body(HttpStatus status, String code, String message, String path, Object details) {
        var m = new LinkedHashMap<String, Object>();
        m.put("timestamp", OffsetDateTime.now().toString());
        m.put("status", status.value());
        m.put("code", code);
        m.put("message", message);
        m.put("path", path);
        if (details != null) m.put("details", details);
        return m;
    }

    private static String path(ServerWebExchange ex) { return ex.getRequest().getPath().value(); }

    @ExceptionHandler(ApiException.class)
    ResponseEntity<Map<String, Object>> api(ApiException e, ServerWebExchange ex) {
        return ResponseEntity.status(e.status()).body(body(e.status(), e.code(), e.getMessage(), path(ex), e.details()));
    }

    @ExceptionHandler(WebExchangeBindException.class)
    ResponseEntity<Map<String, Object>> validation(WebExchangeBindException e, ServerWebExchange ex) {
        var fields = e.getFieldErrors().stream()
                .collect(Collectors.toMap(f -> f.getField(), f -> String.valueOf(f.getDefaultMessage()), (a, b) -> a));
        return ResponseEntity.badRequest().body(body(HttpStatus.BAD_REQUEST, "VALIDATION_ERROR",
                "Campos inválidos", path(ex), fields));
    }

    @ExceptionHandler(DataBufferLimitException.class)
    ResponseEntity<Map<String, Object>> tooLarge(DataBufferLimitException e, ServerWebExchange ex) {
        return ResponseEntity.status(HttpStatus.PAYLOAD_TOO_LARGE).body(body(HttpStatus.PAYLOAD_TOO_LARGE,
                "FILE_TOO_LARGE", "El archivo supera el tamaño máximo permitido", path(ex), null));
    }

    @ExceptionHandler(ServerWebInputException.class)
    ResponseEntity<Map<String, Object>> input(ServerWebInputException e, ServerWebExchange ex) {
        Throwable root = e;
        while (root.getCause() != null) root = root.getCause();
        if (root instanceof DataBufferLimitException) return tooLarge((DataBufferLimitException) root, ex);
        return ResponseEntity.badRequest().body(body(HttpStatus.BAD_REQUEST, "BAD_REQUEST",
                "Solicitud inválida: " + e.getReason(), path(ex), null));
    }

    @ExceptionHandler(DataIntegrityViolationException.class)
    ResponseEntity<Map<String, Object>> integrity(DataIntegrityViolationException e, ServerWebExchange ex) {
        log.warn("Violación de integridad en {}: {}", path(ex), e.getMostSpecificCause().getMessage());
        return ResponseEntity.status(HttpStatus.CONFLICT).body(body(HttpStatus.CONFLICT, "INTEGRITY_VIOLATION",
                "La operación viola una restricción de datos", path(ex), null));
    }

    @ExceptionHandler(Exception.class)
    ResponseEntity<Map<String, Object>> generic(Exception e, ServerWebExchange ex) {
        if (e instanceof org.springframework.web.server.ResponseStatusException rse) {
            var st = HttpStatus.valueOf(rse.getStatusCode().value());
            return ResponseEntity.status(st).body(body(st, st.name(), String.valueOf(rse.getReason()), path(ex), null));
        }
        log.error("Error no controlado en {}", path(ex), e);
        return ResponseEntity.internalServerError().body(body(HttpStatus.INTERNAL_SERVER_ERROR, "INTERNAL_ERROR",
                "Error interno del servidor", path(ex), null));
    }
}
