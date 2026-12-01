package com.upsglam.backend.auth;

import com.fasterxml.jackson.databind.JsonNode;
import com.upsglam.backend.common.ApiException;
import com.upsglam.backend.common.CurrentUser;
import com.upsglam.backend.config.AppProperties;
import jakarta.validation.Valid;
import jakarta.validation.constraints.Email;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.Pattern;
import jakarta.validation.constraints.Size;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.reactive.function.client.ClientResponse;
import org.springframework.web.reactive.function.client.WebClient;
import reactor.core.publisher.Mono;

import java.util.Map;

/**
 * Registro, inicio y cierre de sesión delegados a Supabase Auth (GoTrue REST).
 * El backend NO almacena contraseñas; solo reenvía las credenciales a Supabase Auth
 * y devuelve la sesión (access_token JWT + refresh_token) a la app.
 */
@RestController
@RequestMapping("/api/auth")
public class AuthController {
    private static final Logger log = LoggerFactory.getLogger(AuthController.class);

    private final WebClient http;
    private final AppProperties.Supabase sb;

    public AuthController(@Qualifier("supabaseWebClient") WebClient http, AppProperties props) {
        this.http = http;
        this.sb = props.supabase();
    }

    public record RegisterRequest(@NotBlank @Email String email,
                                  @NotBlank @Size(min = 6, max = 72) String password,
                                  @NotBlank @Size(min = 3, max = 30) @Pattern(regexp = "^[a-zA-Z0-9_.]+$") String username,
                                  @Size(max = 80) String fullName) {}

    public record LoginRequest(@NotBlank @Email String email, @NotBlank String password) {}

    public record RefreshRequest(@NotBlank String refreshToken) {}

    @PostMapping("/register")
    public Mono<Map<String, Object>> register(@Valid @RequestBody RegisterRequest req) {
        var body = Map.of("email", req.email(), "password", req.password(),
                "data", Map.of("username", req.username(), "full_name", req.fullName() == null ? "" : req.fullName()));
        return http.post().uri(sb.authUrl() + "/signup")
                .header("apikey", sb.anonKey())
                .contentType(MediaType.APPLICATION_JSON).bodyValue(body)
                .exchangeToMono(r -> toSession(r, false))
                .doOnSuccess(s -> log.info("AUTH register email={}", req.email()));
    }

    @PostMapping("/login")
    public Mono<Map<String, Object>> login(@Valid @RequestBody LoginRequest req) {
        return http.post().uri(sb.authUrl() + "/token?grant_type=password")
                .header("apikey", sb.anonKey())
                .contentType(MediaType.APPLICATION_JSON)
                .bodyValue(Map.of("email", req.email(), "password", req.password()))
                .exchangeToMono(r -> toSession(r, true));
    }

    @PostMapping("/refresh")
    public Mono<Map<String, Object>> refresh(@Valid @RequestBody RefreshRequest req) {
        return http.post().uri(sb.authUrl() + "/token?grant_type=refresh_token")
                .header("apikey", sb.anonKey())
                .contentType(MediaType.APPLICATION_JSON)
                .bodyValue(Map.of("refresh_token", req.refreshToken()))
                .exchangeToMono(r -> toSession(r, true));
    }

    /** Revoca la sesión en Supabase Auth (refresh tokens). El access token expira según su "exp". */
    @PostMapping("/logout")
    public Mono<Map<String, Object>> logout() {
        return CurrentUser.get().flatMap(u -> http.post().uri(sb.authUrl() + "/logout?scope=local")
                .header("apikey", sb.anonKey())
                .header("Authorization", "Bearer " + u.token())
                .exchangeToMono(r -> r.releaseBody().thenReturn(Map.<String, Object>of("loggedOut", true,
                        "supabaseStatus", r.statusCode().value())))
                .doOnSuccess(x -> log.info("AUTH logout user={}", u.id())));
    }

    private Mono<Map<String, Object>> toSession(ClientResponse r, boolean credentials) {
        return r.bodyToMono(JsonNode.class).defaultIfEmpty(com.fasterxml.jackson.databind.node.NullNode.instance)
                .flatMap(json -> {
                    if (r.statusCode().isError()) {
                        String msg = firstText(json, "msg", "error_description", "message", "error");
                        String code = firstText(json, "error_code", "code");
                        // Supabase responde 400 invalid_grant ante credenciales incorrectas: se expone como 401
                        HttpStatus st = credentials && (r.statusCode().value() == 400 || r.statusCode().value() == 401) ? HttpStatus.UNAUTHORIZED
                                : r.statusCode().value() == 429 ? HttpStatus.TOO_MANY_REQUESTS
                                : r.statusCode().is5xxServerError() ? HttpStatus.BAD_GATEWAY
                                : (r.statusCode().value() == 422 || r.statusCode().value() == 400) ? HttpStatus.BAD_REQUEST
                                : HttpStatus.UNAUTHORIZED;
                        return Mono.error(new ApiException(st, "AUTH_" + (code == null ? "ERROR" : code.toUpperCase()),
                                msg == null ? "Error de autenticación" : msg));
                    }
                    JsonNode user = json.has("user") ? json.get("user") : json;
                    var out = new java.util.LinkedHashMap<String, Object>();
                    out.put("accessToken", text(json, "access_token"));
                    out.put("refreshToken", text(json, "refresh_token"));
                    out.put("expiresIn", json.path("expires_in").isMissingNode() ? null : json.path("expires_in").asLong());
                    out.put("userId", text(user, "id"));
                    out.put("email", text(user, "email"));
                    out.put("emailConfirmationRequired", text(json, "access_token") == null);
                    return Mono.just((Map<String, Object>) out);
                });
    }

    private static String text(JsonNode n, String f) {
        JsonNode v = n == null ? null : n.get(f);
        return v == null || v.isNull() ? null : v.asText();
    }

    private static String firstText(JsonNode n, String... fields) {
        for (String f : fields) { String t = text(n, f); if (t != null) return t; }
        return null;
    }
}
