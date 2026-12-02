package com.upsglam.backend.events;

import org.springframework.stereotype.Component;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Sinks;

import java.time.OffsetDateTime;
import java.util.Map;
import java.util.UUID;

/**
 * Bus de eventos en memoria (Reactor Sinks multicast) para actualización en tiempo real.
 * Los eventos públicos (likes, comentarios, posts) llegan a todas las sesiones;
 * los privados (estado de procesamiento) solo al usuario destino.
 */
@Component
public class EventBus {

    public record AppEvent(String type, UUID targetUserId, Map<String, Object> data, OffsetDateTime at) {}

    private final Sinks.Many<AppEvent> sink = Sinks.many().multicast().directBestEffort();

    public synchronized void publish(String type, Map<String, Object> data) {
        sink.tryEmitNext(new AppEvent(type, null, data, OffsetDateTime.now()));
    }

    public synchronized void publishTo(UUID userId, String type, Map<String, Object> data) {
        sink.tryEmitNext(new AppEvent(type, userId, data, OffsetDateTime.now()));
    }

    public Flux<AppEvent> streamFor(UUID userId) {
        return sink.asFlux().filter(e -> e.targetUserId() == null || e.targetUserId().equals(userId))
                .onBackpressureLatest();
    }
}
