package com.upsglam.backend.profile;

import com.upsglam.backend.common.ApiException;
import com.upsglam.backend.common.CurrentUser;
import com.upsglam.backend.common.Rows;
import jakarta.validation.Valid;
import jakarta.validation.constraints.Pattern;
import jakarta.validation.constraints.Size;
import org.springframework.dao.DataIntegrityViolationException;
import org.springframework.r2dbc.core.DatabaseClient;
import org.springframework.web.bind.annotation.*;
import reactor.core.publisher.Mono;

import java.util.LinkedHashMap;
import java.util.Map;
import java.util.UUID;

/** Perfil del usuario autenticado (relacionado 1:1 con auth.users mediante profiles.id). */
@RestController
@RequestMapping("/api")
public class ProfileController {
    private final DatabaseClient db;

    public ProfileController(DatabaseClient db) { this.db = db; }

    public record UpdateProfile(@Size(min = 3, max = 30) @Pattern(regexp = "^[a-zA-Z0-9_.]+$") String username,
                                @Size(max = 80) String fullName,
                                @Size(max = 300) String bio) {}

    @GetMapping("/health")
    public Map<String, Object> health() { return Map.of("status", "UP", "service", "upsglam-backend"); }

    @GetMapping("/me")
    public Mono<Map<String, Object>> me() {
        return CurrentUser.get().flatMap(u -> load(u.id()).map(m -> { m.put("email", u.email()); return m; }));
    }

    @GetMapping("/users/{id}")
    public Mono<Map<String, Object>> user(@PathVariable UUID id) {
        return CurrentUser.get().then(load(id));
    }

    @PatchMapping("/me")
    public Mono<Map<String, Object>> update(@Valid @RequestBody UpdateProfile body) {
        return CurrentUser.get().flatMap(u -> db.sql("update profiles set username=coalesce(nullif(:un,''),username), " +
                        "full_name=coalesce(nullif(:fn,''),full_name), bio=coalesce(nullif(:bio,''),bio) where id=:id")
                .bind("id", u.id())
                .bind("un", body.username() == null ? "" : body.username()).bind("fn", body.fullName() == null ? "" : body.fullName())
                .bind("bio", body.bio() == null ? "" : body.bio())
                .fetch().rowsUpdated()
                .onErrorMap(DataIntegrityViolationException.class, e -> ApiException.conflict("USERNAME_TAKEN", "El nombre de usuario ya existe"))
                .then(me()));
    }

    private Mono<Map<String, Object>> load(UUID id) {
        return db.sql("""
                        select p.id, p.username, p.full_name, p.bio, p.avatar_url, p.created_at,
                          (select count(*) from posts where user_id=p.id) as posts,
                          (select count(*) from processing_requests where user_id=p.id) as requests,
                          (select count(*) from processing_requests where user_id=p.id and status='COMPLETED') as completed
                        from profiles p where p.id=:id""")
                .bind("id", id)
                .map((r, m) -> {
                    var o = new LinkedHashMap<String, Object>();
                    o.put("id", Rows.uuid(r, "id"));
                    o.put("username", Rows.str(r, "username"));
                    o.put("fullName", Rows.str(r, "full_name"));
                    o.put("bio", Rows.str(r, "bio"));
                    o.put("avatarUrl", Rows.str(r, "avatar_url"));
                    o.put("createdAt", Rows.ts(r, "created_at"));
                    o.put("postCount", Rows.lng(r, "posts"));
                    o.put("requestCount", Rows.lng(r, "requests"));
                    o.put("completedCount", Rows.lng(r, "completed"));
                    return (Map<String, Object>) o;
                }).one()
                .switchIfEmpty(Mono.error(ApiException.notFound("Perfil no encontrado")));
    }
}
