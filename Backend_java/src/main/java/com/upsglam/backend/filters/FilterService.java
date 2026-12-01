package com.upsglam.backend.filters;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ObjectNode;
import com.upsglam.backend.common.ApiException;
import com.upsglam.backend.common.Rows;
import org.springframework.r2dbc.core.DatabaseClient;
import org.springframework.stereotype.Service;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;

import java.util.ArrayList;
import java.util.Iterator;
import java.util.List;
import java.util.Map;

/**
 * Catálogo de filtros (tabla public.filters) y validación de parámetros contra params_schema.
 * Rechaza filtros desconocidos/deshabilitados y parámetros fuera de rango ANTES de usar la GPU.
 */
@Service
public class FilterService {
    private final DatabaseClient db;
    private final ObjectMapper om;

    public FilterService(DatabaseClient db, ObjectMapper om) {
        this.db = db;
        this.om = om;
    }

    public record FilterDto(String code, String name, String description, String kind, JsonNode paramsSchema) {}

    public Flux<FilterDto> list() {
        return db.sql("select code, name, description, kind::text as kind, params_schema::text as ps from filters where enabled order by sort_order")
                .map((r, m) -> new FilterDto(Rows.str(r, "code"), Rows.str(r, "name"), Rows.str(r, "description"),
                        Rows.str(r, "kind"), parse(Rows.str(r, "ps"))))
                .all();
    }

    public Mono<FilterDto> get(String code) {
        return list().filter(f -> f.code().equals(code)).next()
                .switchIfEmpty(Mono.error(new ApiException(org.springframework.http.HttpStatus.BAD_REQUEST, "UNKNOWN_FILTER",
                        "Filtro desconocido o deshabilitado: '" + code + "'")));
    }

    /** Devuelve los parámetros normalizados (con valores por defecto) o lanza INVALID_PARAMS. */
    public ObjectNode validateParams(FilterDto filter, JsonNode given) {
        ObjectNode out = om.createObjectNode();
        List<String> errors = new ArrayList<>();
        JsonNode schema = filter.paramsSchema();
        if (given != null && !given.isNull() && !given.isObject()) {
            throw new ApiException(org.springframework.http.HttpStatus.BAD_REQUEST, "INVALID_PARAMS", "params debe ser un objeto JSON");
        }
        if (given != null && given.isObject()) {
            for (Iterator<String> it = given.fieldNames(); it.hasNext(); ) {
                String k = it.next();
                if (!schema.has(k)) errors.add("Parámetro no permitido para '" + filter.code() + "': " + k);
            }
        }
        for (Iterator<Map.Entry<String, JsonNode>> it = schema.fields(); it.hasNext(); ) {
            var e = it.next();
            String name = e.getKey();
            JsonNode s = e.getValue();
            JsonNode v = given != null && given.has(name) && !given.get(name).isNull() ? given.get(name) : s.get("default");
            String type = s.path("type").asText();
            switch (type) {
                case "int" -> {
                    if (!v.isNumber() || v.asDouble() != Math.rint(v.asDouble())) { errors.add(name + " debe ser entero"); continue; }
                    long x = v.asLong();
                    if (s.has("min") && x < s.get("min").asLong()) errors.add(name + " < " + s.get("min").asLong());
                    else if (s.has("max") && x > s.get("max").asLong()) errors.add(name + " > " + s.get("max").asLong());
                    else if (s.path("odd").asBoolean(false) && x % 2 == 0) errors.add(name + " debe ser impar");
                    else out.put(name, x);
                }
                case "float" -> {
                    if (!v.isNumber() || Double.isNaN(v.asDouble()) || Double.isInfinite(v.asDouble())) { errors.add(name + " debe ser numérico"); continue; }
                    double x = v.asDouble();
                    if (s.has("min") && x < s.get("min").asDouble()) errors.add(name + " < " + s.get("min").asDouble());
                    else if (s.has("max") && x > s.get("max").asDouble()) errors.add(name + " > " + s.get("max").asDouble());
                    else out.put(name, x);
                }
                case "enum" -> {
                    boolean ok = false;
                    for (JsonNode allowed : s.path("values")) {
                        if (allowed.isNumber() && v.isNumber() && allowed.asDouble() == v.asDouble()) { ok = true; out.set(name, allowed); }
                        else if (allowed.isTextual() && allowed.asText().equals(v.asText()) && v.isTextual()) { ok = true; out.set(name, allowed); }
                    }
                    if (!ok) errors.add(name + " debe ser uno de " + s.path("values"));
                }
                default -> errors.add("Tipo de parámetro no soportado en el catálogo: " + type);
            }
        }
        if (!errors.isEmpty()) {
            throw new ApiException(org.springframework.http.HttpStatus.BAD_REQUEST, "INVALID_PARAMS",
                    "Parámetros no permitidos para el filtro '" + filter.code() + "'", errors);
        }
        return out;
    }

    private JsonNode parse(String s) {
        try { return om.readTree(s == null ? "{}" : s); } catch (Exception e) { return om.createObjectNode(); }
    }
}
