package com.upsglam.backend.posts;

import com.upsglam.backend.common.CurrentUser;
import jakarta.validation.Valid;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Size;
import org.springframework.http.HttpStatus;
import org.springframework.web.bind.annotation.*;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;

import java.time.OffsetDateTime;
import java.util.Map;
import java.util.UUID;

@RestController
@RequestMapping("/api")
public class PostController {
    private final PostService posts;

    public PostController(PostService posts) { this.posts = posts; }

    public record CreatePost(@NotNull UUID requestId, @Size(max = 500) String caption) {}
    public record UpdatePost(@Size(max = 500) String caption) {}
    public record NewComment(@Size(min = 1, max = 500) String content) {}

    @GetMapping("/posts")
    public Flux<Map<String, Object>> feed(@RequestParam(defaultValue = "20") int limit,
                                          @RequestParam(required = false) OffsetDateTime before,
                                          @RequestParam(required = false) UUID userId,
                                          @RequestParam(defaultValue = "all") String scope) {
        return CurrentUser.get().flatMapMany(u -> posts.feed(u.id(), limit, before, userId, "following".equalsIgnoreCase(scope)));
    }

    @GetMapping("/posts/{id}")
    public Mono<Map<String, Object>> get(@PathVariable UUID id) {
        return CurrentUser.get().flatMap(u -> posts.get(u.id(), id));
    }

    @PostMapping("/posts")
    @ResponseStatus(HttpStatus.CREATED)
    public Mono<Map<String, Object>> create(@Valid @RequestBody CreatePost body) {
        return CurrentUser.get().flatMap(u -> posts.create(u.id(), body.requestId(), body.caption()));
    }

    @PatchMapping("/posts/{id}")
    public Mono<Map<String, Object>> update(@PathVariable UUID id, @Valid @RequestBody UpdatePost body) {
        return CurrentUser.get().flatMap(u -> posts.updateCaption(u.id(), id, body.caption()));
    }

    @DeleteMapping("/posts/{id}")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    public Mono<Void> delete(@PathVariable UUID id) {
        return CurrentUser.get().flatMap(u -> posts.delete(u.id(), id));
    }

    @PutMapping("/posts/{id}/like")
    public Mono<Map<String, Object>> like(@PathVariable UUID id) {
        return CurrentUser.get().flatMap(u -> posts.like(u.id(), id, true));
    }

    @DeleteMapping("/posts/{id}/like")
    public Mono<Map<String, Object>> unlike(@PathVariable UUID id) {
        return CurrentUser.get().flatMap(u -> posts.like(u.id(), id, false));
    }

    @GetMapping("/posts/{id}/comments")
    public Flux<Map<String, Object>> comments(@PathVariable UUID id) {
        return posts.comments(id);
    }

    @PostMapping("/posts/{id}/comments")
    @ResponseStatus(HttpStatus.CREATED)
    public Mono<Map<String, Object>> addComment(@PathVariable UUID id, @Valid @RequestBody NewComment body) {
        return CurrentUser.get().flatMap(u -> posts.addComment(u.id(), id, body.content()));
    }

    @DeleteMapping("/comments/{id}")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    public Mono<Void> deleteComment(@PathVariable UUID id) {
        return CurrentUser.get().flatMap(u -> posts.deleteComment(u.id(), id));
    }
}
