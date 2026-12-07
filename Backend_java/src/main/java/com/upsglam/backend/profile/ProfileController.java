package com.upsglam.backend.profile;

import com.upsglam.backend.common.ApiException;
import com.upsglam.backend.common.CurrentUser;
import com.upsglam.backend.common.Rows;
import com.upsglam.backend.events.EventBus;
import io.r2dbc.spi.Row;
import jakarta.validation.Valid;
import jakarta.validation.constraints.Pattern;
import jakarta.validation.constraints.Size;
import org.springframework.dao.DataIntegrityViolationException;
import org.springframework.r2dbc.core.DatabaseClient;
import org.springframework.web.bind.annotation.*;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;

import java.util.LinkedHashMap;
import java.util.Map;
import java.util.UUID;

/**
 * Perfiles (1:1 con auth.users) y red social estilo Instagram:
 * ver perfiles de otros, seguir / dejar de seguir, seguidores, seguidos y búsqueda de usuarios.
 */
@RestController
@RequestMapping("/api")
public class ProfileController {
    private final DatabaseClient db;
    private final EventBus bus;

    public ProfileController(DatabaseClient db, EventBus bus) {
        this.db = db;
        this.bus = bus;
    }

    public record UpdateProfile(@Size(min = 3, max = 30) @Pattern(regexp = "^[a-zA-Z0-9_.]+$") String username,
                                @Size(max = 80) String fullName,
                                @Size(max = 300) String bio) {}

    @GetMapping("/health")
    public Map<String, Object> health() { return Map.of("status", "UP", "service", "upsglam-backend"); }

    @GetMapping("/me")
    public Mono<Map<String, Object>> me() {
        return CurrentUser.get().flatMap(u -> load(u.id(), u.id()).map(m -> { m.put("email", u.email()); return m; }));
    }

    /** Perfil de cualquier usuario (sin email), con contadores y si lo sigo. */
    @GetMapping("/users/{id}")
    public Mono<Map<String, Object>> user(@PathVariable UUID id) {
        return CurrentUser.get().flatMap(u -> load(id, u.id()));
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

    // ------------------------------------------------------------------ seguir

    @PutMapping("/users/{id}/follow")
    public Mono<Map<String, Object>> follow(@PathVariable UUID id) {
        return CurrentUser.get().flatMap(u -> {
            if (u.id().equals(id)) return Mono.error(ApiException.badRequest("SELF_FOLLOW", "No puedes seguirte a ti mismo"));
            return exists(id)
                    .then(db.sql("insert into follows(follower_id, followed_id) values(:me,:id) on conflict do nothing")
                            .bind("me", u.id()).bind("id", id).fetch().rowsUpdated())
                    .then(load(id, u.id()))
                    .doOnSuccess(p -> bus.publish("FOLLOW_UPDATED", Map.of("userId", id, "followerId", u.id(), "following", true,
                            "followers", p.get("followers"))));
        });
    }

    @DeleteMapping("/users/{id}/follow")
    public Mono<Map<String, Object>> unfollow(@PathVariable UUID id) {
        return CurrentUser.get().flatMap(u -> exists(id)
                .then(db.sql("delete from follows where follower_id=:me and followed_id=:id")
                        .bind("me", u.id()).bind("id", id).fetch().rowsUpdated())
                .then(load(id, u.id()))
                .doOnSuccess(p -> bus.publish("FOLLOW_UPDATED", Map.of("userId", id, "followerId", u.id(), "following", false,
                        "followers", p.get("followers")))));
    }

    @GetMapping("/users/{id}/followers")
    public Flux<Map<String, Object>> followers(@PathVariable UUID id) {
        return CurrentUser.get().flatMapMany(u -> list(
                "select p.id, p.username, p.full_name, p.avatar_url, " +
                        "exists(select 1 from follows x where x.follower_id=:me and x.followed_id=p.id) as followed_by_me " +
                        "from follows f join profiles p on p.id=f.follower_id where f.followed_id=:id order by f.created_at desc limit 200",
                id, u.id()));
    }

    @GetMapping("/users/{id}/following")
    public Flux<Map<String, Object>> following(@PathVariable UUID id) {
        return CurrentUser.get().flatMapMany(u -> list(
                "select p.id, p.username, p.full_name, p.avatar_url, " +
                        "exists(select 1 from follows x where x.follower_id=:me and x.followed_id=p.id) as followed_by_me " +
                        "from follows f join profiles p on p.id=f.followed_id where f.follower_id=:id order by f.created_at desc limit 200",
                id, u.id()));
    }

    /** Búsqueda por usuario o nombre (sin texto: sugerencias = usuarios con más publicaciones). */
    @GetMapping("/users")
    public Flux<Map<String, Object>> search(@RequestParam(defaultValue = "") String q) {
        String term = "%" + q.trim().toLowerCase().replace("%", "").replace("_", "\\_") + "%";
        return CurrentUser.get().flatMapMany(u -> db.sql(
                        "select p.id, p.username, p.full_name, p.avatar_url, " +
                                "exists(select 1 from follows x where x.follower_id=:me and x.followed_id=p.id) as followed_by_me, " +
                                "(select count(*) from posts po where po.user_id=p.id) as posts " +
                                "from profiles p where p.id <> :me and (lower(p.username) like :q or lower(coalesce(p.full_name,'')) like :q) " +
                                "order by posts desc, p.username limit 30")
                .bind("me", u.id()).bind("q", term)
                .map((r, m) -> userRow(r)).all());
    }

    // ------------------------------------------------------------------ util

    private Mono<Void> exists(UUID id) {
        return db.sql("select 1 from profiles where id=:id").bind("id", id).map((r, m) -> 1).one()
                .switchIfEmpty(Mono.error(ApiException.notFound("Usuario no encontrado"))).then();
    }

    private Flux<Map<String, Object>> list(String sql, UUID id, UUID me) {
        return db.sql(sql).bind("id", id).bind("me", me).map((r, m) -> userRow(r)).all();
    }

    private Map<String, Object> userRow(Row r) {
        var o = new LinkedHashMap<String, Object>();
        o.put("id", Rows.uuid(r, "id"));
        o.put("username", Rows.str(r, "username"));
        o.put("fullName", Rows.str(r, "full_name"));
        o.put("avatarUrl", Rows.str(r, "avatar_url"));
        o.put("followedByMe", Boolean.TRUE.equals(Rows.bool(r, "followed_by_me")));
        return o;
    }

    private Mono<Map<String, Object>> load(UUID id, UUID me) {
        return db.sql("""
                        select p.id, p.username, p.full_name, p.bio, p.avatar_url, p.created_at,
                          (select count(*) from posts where user_id=p.id) as posts,
                          (select count(*) from processing_requests where user_id=p.id) as requests,
                          (select count(*) from processing_requests where user_id=p.id and status='COMPLETED') as completed,
                          (select count(*) from follows where followed_id=p.id) as followers,
                          (select count(*) from follows where follower_id=p.id) as following,
                          exists(select 1 from follows where follower_id=:me and followed_id=p.id) as followed_by_me,
                          exists(select 1 from follows where follower_id=p.id and followed_id=:me) as follows_me
                        from profiles p where p.id=:id""")
                .bind("id", id).bind("me", me)
                .map((r, m) -> {
                    var o = new LinkedHashMap<String, Object>();
                    o.put("id", Rows.uuid(r, "id"));
                    o.put("username", Rows.str(r, "username"));
                    o.put("fullName", Rows.str(r, "full_name"));
                    o.put("bio", Rows.str(r, "bio"));
                    o.put("avatarUrl", Rows.str(r, "avatar_url"));
                    o.put("createdAt", Rows.ts(r, "created_at"));
                    o.put("postCount", Rows.lng(r, "posts"));
                    o.put("followers", Rows.lng(r, "followers"));
                    o.put("following", Rows.lng(r, "following"));
                    o.put("followedByMe", Boolean.TRUE.equals(Rows.bool(r, "followed_by_me")));
                    o.put("followsMe", Boolean.TRUE.equals(Rows.bool(r, "follows_me")));
                    o.put("isMe", id.equals(me));
                    // El historial de procesamiento es privado: solo se exponen sus contadores al propio usuario.
                    if (id.equals(me)) {
                        o.put("requestCount", Rows.lng(r, "requests"));
                        o.put("completedCount", Rows.lng(r, "completed"));
                    }
                    return (Map<String, Object>) o;
                }).one()
                .switchIfEmpty(Mono.error(ApiException.notFound("Perfil no encontrado")));
    }
}
