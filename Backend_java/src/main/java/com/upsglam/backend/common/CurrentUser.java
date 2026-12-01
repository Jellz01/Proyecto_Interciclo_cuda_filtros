package com.upsglam.backend.common;

import org.springframework.security.core.context.ReactiveSecurityContextHolder;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.security.oauth2.server.resource.authentication.JwtAuthenticationToken;
import reactor.core.publisher.Mono;

import java.util.UUID;

/** Usuario autenticado obtenido del JWT validado de Supabase Auth (claim "sub"). */
public record CurrentUser(UUID id, String email, String token) {

    public static Mono<CurrentUser> get() {
        return ReactiveSecurityContextHolder.getContext()
                .map(ctx -> ctx.getAuthentication())
                .filter(a -> a instanceof JwtAuthenticationToken)
                .map(a -> {
                    Jwt jwt = ((JwtAuthenticationToken) a).getToken();
                    return new CurrentUser(UUID.fromString(jwt.getSubject()), jwt.getClaimAsString("email"), jwt.getTokenValue());
                })
                .switchIfEmpty(Mono.error(new ApiException(org.springframework.http.HttpStatus.UNAUTHORIZED,
                        "UNAUTHORIZED", "Usuario no autenticado")));
    }
}
