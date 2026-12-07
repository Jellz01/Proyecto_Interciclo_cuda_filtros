package com.upsglam.backend.posts;

import com.upsglam.backend.common.ApiException;
import com.upsglam.backend.common.Rows;
import com.upsglam.backend.events.EventBus;
import com.upsglam.backend.storage.StorageClient;
import io.r2dbc.spi.Row;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.r2dbc.core.DatabaseClient;
import org.springframework.stereotype.Service;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;

import java.time.OffsetDateTime;
import java.util.*;

/** Publicaciones, feed cronológico, likes y comentarios. La propiedad se verifica en cada operación. */
@Service
public class PostService {
    private static final Logger log = LoggerFactory.getLogger(PostService.class);
    private final DatabaseClient db;
    private final StorageClient storage;
    private final EventBus bus;

    public PostService(DatabaseClient db, StorageClient storage, EventBus bus) {
        this.db = db;
        this.storage = storage;
        this.bus = bus;
    }

    private static final String FEED = """
            select f.id, f.user_id, f.username, f.avatar_url, f.request_id, f.image_path, f.caption, f.created_at,
                   f.updated_at, f.filter_code, f.like_count, f.comment_count,
                   exists(select 1 from likes l where l.post_id=f.id and l.user_id=:me) as liked_by_me,
                   m.gpu_time, m.threads_total, m.kernel_launches, m.gpu_name,
                   m.block_x, m.block_y, m.block_z, m.grid_x, m.grid_y, m.grid_z,
                   fl.name as filter_name, fl.kind::text as filter_kind
            from feed_view f
            left join gpu_metrics m on m.request_id = f.request_id
            left join filters fl on fl.code = f.filter_code
            """;

    private static int nz(Integer v) { return v == null ? 1 : v; }

    private Map<String, Object> post(Row r) {
        var m = new LinkedHashMap<String, Object>();
        m.put("id", Rows.uuid(r, "id"));
        m.put("userId", Rows.uuid(r, "user_id"));
        m.put("username", Rows.str(r, "username"));
        m.put("avatarUrl", Rows.str(r, "avatar_url"));
        m.put("requestId", Rows.uuid(r, "request_id"));
        m.put("imageUrl", storage.publicUrl(Rows.str(r, "image_path")));
        m.put("caption", Rows.str(r, "caption"));
        m.put("filter", Rows.str(r, "filter_code"));
        m.put("likeCount", Rows.lng(r, "like_count"));
        m.put("commentCount", Rows.lng(r, "comment_count"));
        m.put("likedByMe", Rows.bool(r, "liked_by_me"));
        m.put("createdAt", Rows.ts(r, "created_at"));
        m.put("updatedAt", Rows.ts(r, "updated_at"));
        m.put("filterName", Rows.str(r, "filter_name"));
        m.put("filterKind", Rows.str(r, "filter_kind"));
        // "Hecho en GPU": métricas reales de la solicitud que generó la imagen (null = no disponibles)
        var g = new LinkedHashMap<String, Object>();
        g.put("gpuTimeMs", Rows.dbl(r, "gpu_time"));
        g.put("threadsTotal", Rows.lng(r, "threads_total"));
        g.put("kernelLaunches", Rows.integer(r, "kernel_launches"));
        g.put("gpuName", Rows.str(r, "gpu_name"));
        Integer bx = Rows.integer(r, "block_x"), gx = Rows.integer(r, "grid_x");
        g.put("block", bx == null ? null : List.of(bx, nz(Rows.integer(r, "block_y")), nz(Rows.integer(r, "block_z"))));
        g.put("grid", gx == null ? null : List.of(gx, nz(Rows.integer(r, "grid_y")), nz(Rows.integer(r, "grid_z"))));
        m.put("gpu", g);
        return m;
    }

    /** Feed cronológico (más reciente primero), paginado por cursor "before". Filtro opcional por autor. */
    public Flux<Map<String, Object>> feed(UUID me, int limit, OffsetDateTime before, UUID authorId) {
        return feed(me, limit, before, authorId, false);
    }

    /** following=true: solo publicaciones propias y de las cuentas que sigo (estilo Instagram). */
    public Flux<Map<String, Object>> feed(UUID me, int limit, OffsetDateTime before, UUID authorId, boolean following) {
        String sql = FEED + " where f.created_at < :b" + (authorId != null ? " and f.user_id = :a" : "")
                + (following ? " and (f.user_id = :me or f.user_id in (select followed_id from follows where follower_id = :me))" : "")
                + " order by f.created_at desc, f.id desc limit :l";
        var spec = db.sql(sql).bind("me", me)
                .bind("b", before == null ? OffsetDateTime.now().plusYears(1) : before)
                .bind("l", Math.min(Math.max(limit, 1), 50));
        if (authorId != null) spec = spec.bind("a", authorId);
        return spec.map((r, md) -> post(r)).all();
    }

    public Mono<Map<String, Object>> get(UUID me, UUID id) {
        return db.sql(FEED + " where f.id = :id").bind("me", me).bind("id", id)
                .map((r, md) -> post(r)).one()
                .switchIfEmpty(Mono.error(ApiException.notFound("Publicación no encontrada")));
    }

    /** Publica un resultado COMPLETADO y propio: copia el PNG al bucket público y crea el post. */
    public Mono<Map<String, Object>> create(UUID me, UUID requestId, String caption) {
        return db.sql("select r.user_id, r.status::text as status, r.result_path, " +
                        "(select id from posts p where p.request_id = r.id) as post_id from processing_requests r where r.id = :id")
                .bind("id", requestId)
                .map((r, m) -> new Object[]{Rows.uuid(r, "user_id"), Rows.str(r, "status"), Rows.str(r, "result_path"), Rows.uuid(r, "post_id")})
                .one()
                .switchIfEmpty(Mono.error(ApiException.notFound("Solicitud de procesamiento no encontrada")))
                .flatMap(row -> {
                    if (!me.equals(row[0])) return Mono.error(ApiException.forbidden("Solo puede publicar sus propios resultados"));
                    if (!"COMPLETED".equals(row[1]) || row[2] == null)
                        return Mono.error(ApiException.conflict("REQUEST_NOT_COMPLETED", "La solicitud aún no tiene un resultado completado"));
                    if (row[3] != null) return Mono.error(ApiException.conflict("ALREADY_PUBLISHED", "Este resultado ya fue publicado"));
                    UUID postId = UUID.randomUUID();
                    String publicPath = me + "/" + postId + ".png";
                    return storage.copy(storage.privateBucket(), (String) row[2], storage.publicBucket(), publicPath)
                            .then(db.sql("insert into posts(id,user_id,request_id,image_path,caption) values(:id,:u,:r,:p,:c)")
                                    .bind("id", postId).bind("u", me).bind("r", requestId).bind("p", publicPath)
                                    .bind("c", caption == null ? "" : caption.trim())
                                    .fetch().rowsUpdated()
                                    .onErrorResume(e -> storage.delete(storage.publicBucket(), List.of(publicPath)).then(Mono.<Long>error(e))))
                            .then(get(me, postId))
                            .doOnSuccess(p -> {
                                log.info("POST created id={} user={} request={}", postId, me, requestId);
                                bus.publish("POST_CREATED", Map.of("postId", postId, "userId", me));
                            });
                });
    }

    private Mono<UUID> ownerOf(UUID postId) {
        return db.sql("select user_id from posts where id=:id").bind("id", postId)
                .map((r, m) -> r.get("user_id", UUID.class)).one()
                .switchIfEmpty(Mono.error(ApiException.notFound("Publicación no encontrada")));
    }

    public Mono<Map<String, Object>> updateCaption(UUID me, UUID postId, String caption) {
        return ownerOf(postId).flatMap(owner -> {
            if (!owner.equals(me)) return Mono.error(ApiException.forbidden("Solo el propietario puede modificar la publicación"));
            return db.sql("update posts set caption=:c where id=:id and user_id=:u")
                    .bind("c", caption == null ? "" : caption.trim()).bind("id", postId).bind("u", me)
                    .fetch().rowsUpdated()
                    .then(get(me, postId))
                    .doOnSuccess(p -> bus.publish("POST_UPDATED", Map.of("postId", postId, "caption", String.valueOf(p.get("caption")))));
        });
    }

    public Mono<Void> delete(UUID me, UUID postId) {
        return ownerOf(postId).flatMap(owner -> {
            if (!owner.equals(me)) return Mono.error(ApiException.forbidden("Solo el propietario puede eliminar la publicación"));
            return db.sql("delete from posts where id=:id and user_id=:u returning image_path")
                    .bind("id", postId).bind("u", me)
                    .map((r, m) -> r.get("image_path", String.class)).one()
                    .flatMap(path -> storage.delete(storage.publicBucket(), List.of(path)))
                    .doOnSuccess(x -> {
                        log.info("POST deleted id={} user={}", postId, me);
                        bus.publish("POST_DELETED", Map.of("postId", postId));
                    });
        });
    }

    // ---------------------------------------------------------------- likes

    public Mono<Map<String, Object>> like(UUID me, UUID postId, boolean on) {
        var op = on
                ? db.sql("insert into likes(post_id,user_id) values(:p,:u) on conflict do nothing")
                : db.sql("delete from likes where post_id=:p and user_id=:u");
        return ownerOf(postId)
                .then(op.bind("p", postId).bind("u", me).fetch().rowsUpdated())
                .then(db.sql("select count(*) as c, bool_or(user_id = :u) as mine from likes where post_id=:p")
                        .bind("p", postId).bind("u", me)
                        .map((r, m) -> Map.<String, Object>of("postId", postId,
                                "likeCount", Rows.lng(r, "c"),
                                "likedByMe", Boolean.TRUE.equals(Rows.bool(r, "mine")))).one())
                .doOnSuccess(m -> bus.publish("LIKE_UPDATED", Map.of("postId", postId, "likeCount", m.get("likeCount"),
                        "userId", me, "liked", on)));
    }

    // ---------------------------------------------------------------- comentarios

    private static final String COMMENT_SELECT = """
            select c.id, c.post_id, c.user_id, p.username, p.avatar_url, c.content, c.created_at
            from comments c join profiles p on p.id = c.user_id
            """;

    private Map<String, Object> comment(Row r) {
        var m = new LinkedHashMap<String, Object>();
        m.put("id", Rows.uuid(r, "id"));
        m.put("postId", Rows.uuid(r, "post_id"));
        m.put("userId", Rows.uuid(r, "user_id"));
        m.put("username", Rows.str(r, "username"));
        m.put("avatarUrl", Rows.str(r, "avatar_url"));
        m.put("content", Rows.str(r, "content"));
        m.put("createdAt", Rows.ts(r, "created_at"));
        return m;
    }

    public Flux<Map<String, Object>> comments(UUID postId) {
        return ownerOf(postId).thenMany(db.sql(COMMENT_SELECT + " where c.post_id=:p order by c.created_at asc limit 500")
                .bind("p", postId).map((r, m) -> comment(r)).all());
    }

    public Mono<Map<String, Object>> addComment(UUID me, UUID postId, String content) {
        String text = content == null ? "" : content.trim();
        if (text.isEmpty() || text.length() > 500)
            return Mono.error(ApiException.badRequest("INVALID_COMMENT", "El comentario debe tener entre 1 y 500 caracteres"));
        UUID id = UUID.randomUUID();
        return ownerOf(postId)
                .then(db.sql("insert into comments(id,post_id,user_id,content) values(:id,:p,:u,:c)")
                        .bind("id", id).bind("p", postId).bind("u", me).bind("c", text).fetch().rowsUpdated())
                .then(db.sql(COMMENT_SELECT + " where c.id=:id").bind("id", id).map((r, m) -> comment(r)).one())
                .flatMap(c -> commentCount(postId).map(n -> {
                    bus.publish("COMMENT_ADDED", Map.of("postId", postId, "comment", c, "commentCount", n));
                    return c;
                }));
    }

    public Mono<Void> deleteComment(UUID me, UUID commentId) {
        return db.sql("select c.post_id, c.user_id, p.user_id as post_owner from comments c join posts p on p.id=c.post_id where c.id=:id")
                .bind("id", commentId)
                .map((r, m) -> new UUID[]{Rows.uuid(r, "post_id"), Rows.uuid(r, "user_id"), Rows.uuid(r, "post_owner")}).one()
                .switchIfEmpty(Mono.error(ApiException.notFound("Comentario no encontrado")))
                .flatMap(x -> {
                    if (!me.equals(x[1]) && !me.equals(x[2]))
                        return Mono.error(ApiException.forbidden("Solo el autor del comentario o el dueño de la publicación pueden eliminarlo"));
                    return db.sql("delete from comments where id=:id").bind("id", commentId).fetch().rowsUpdated()
                            .then(commentCount(x[0]))
                            .doOnSuccess(n -> bus.publish("COMMENT_DELETED", Map.of("postId", x[0], "commentId", commentId, "commentCount", n)))
                            .then();
                });
    }

    private Mono<Long> commentCount(UUID postId) {
        return db.sql("select count(*) as c from comments where post_id=:p").bind("p", postId)
                .map((r, m) -> Rows.lng(r, "c")).one();
    }
}
