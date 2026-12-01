package com.upsglam.backend.config;

import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.http.HttpMethod;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.security.config.annotation.web.reactive.EnableWebFluxSecurity;
import org.springframework.security.config.web.server.ServerHttpSecurity;
import org.springframework.security.oauth2.core.DelegatingOAuth2TokenValidator;
import org.springframework.security.oauth2.core.OAuth2Error;
import org.springframework.security.oauth2.core.OAuth2TokenValidator;
import org.springframework.security.oauth2.core.OAuth2TokenValidatorResult;
import org.springframework.security.oauth2.jose.jws.MacAlgorithm;
import org.springframework.security.oauth2.jose.jws.SignatureAlgorithm;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.security.oauth2.jwt.JwtValidators;
import org.springframework.security.oauth2.jwt.NimbusReactiveJwtDecoder;
import org.springframework.security.oauth2.jwt.ReactiveJwtDecoder;
import org.springframework.security.web.server.SecurityWebFilterChain;
import reactor.core.publisher.Mono;

import javax.crypto.spec.SecretKeySpec;
import java.nio.charset.StandardCharsets;

/**
 * Valida la identidad del usuario en cada operación protegida usando el access token (JWT)
 * emitido por Supabase Auth. Se aceptan:
 *  - Proyectos con claves asimétricas (JWKS en /auth/v1/.well-known/jwks.json) -> ES256/RS256
 *  - Proyectos con "legacy JWT secret" (HS256) si se define SUPABASE_JWT_SECRET
 * Además se verifica issuer (= SUPABASE_URL/auth/v1), expiración y rol "authenticated".
 */
@Configuration
@EnableWebFluxSecurity
public class SecurityConfig {

    @Bean
    SecurityWebFilterChain securityFilterChain(ServerHttpSecurity http) {
        return http
                .csrf(ServerHttpSecurity.CsrfSpec::disable)
                .httpBasic(ServerHttpSecurity.HttpBasicSpec::disable)
                .formLogin(ServerHttpSecurity.FormLoginSpec::disable)
                .authorizeExchange(ex -> ex
                        .pathMatchers(HttpMethod.POST, "/api/auth/register", "/api/auth/login", "/api/auth/refresh").permitAll()
                        .pathMatchers("/actuator/health", "/api/health").permitAll()
                        .pathMatchers("/api/**").authenticated()
                        .anyExchange().denyAll())
                .oauth2ResourceServer(o -> o
                        .jwt(j -> {})
                        .authenticationEntryPoint((exchange, e) -> writeError(exchange, HttpStatus.UNAUTHORIZED,
                                "UNAUTHORIZED", "Token ausente, inválido o expirado. Inicie sesión nuevamente.")))
                .exceptionHandling(e -> e.accessDeniedHandler((exchange, ex2) ->
                        writeError(exchange, HttpStatus.FORBIDDEN, "FORBIDDEN", "Acceso denegado")))
                .build();
    }

    private static Mono<Void> writeError(org.springframework.web.server.ServerWebExchange exchange,
                                         HttpStatus status, String code, String message) {
        var res = exchange.getResponse();
        res.setStatusCode(status);
        res.getHeaders().setContentType(MediaType.APPLICATION_JSON);
        String body = "{\"status\":" + status.value() + ",\"code\":\"" + code + "\",\"message\":\"" + message
                + "\",\"path\":\"" + exchange.getRequest().getPath().value() + "\"}";
        var buf = res.bufferFactory().wrap(body.getBytes(StandardCharsets.UTF_8));
        return res.writeWith(Mono.just(buf));
    }

    @Bean
    ReactiveJwtDecoder jwtDecoder(AppProperties props) {
        var sb = props.supabase();
        NimbusReactiveJwtDecoder decoder;
        if (sb.jwtSecret() != null && !sb.jwtSecret().isBlank()) {
            var key = new SecretKeySpec(sb.jwtSecret().getBytes(StandardCharsets.UTF_8), "HmacSHA256");
            decoder = NimbusReactiveJwtDecoder.withSecretKey(key).macAlgorithm(MacAlgorithm.HS256).build();
        } else {
            decoder = NimbusReactiveJwtDecoder.withJwkSetUri(sb.authUrl() + "/.well-known/jwks.json")
                    .jwsAlgorithm(SignatureAlgorithm.ES256)
                    .jwsAlgorithm(SignatureAlgorithm.RS256)
                    .build();
        }
        OAuth2TokenValidator<Jwt> roleValidator = jwt -> "authenticated".equals(jwt.getClaimAsString("role"))
                ? OAuth2TokenValidatorResult.success()
                : OAuth2TokenValidatorResult.failure(new OAuth2Error("invalid_token", "role != authenticated", null));
        decoder.setJwtValidator(new DelegatingOAuth2TokenValidator<>(
                JwtValidators.createDefaultWithIssuer(sb.authUrl()), roleValidator));
        return decoder;
    }
}
