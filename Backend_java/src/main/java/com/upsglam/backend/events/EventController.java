package com.upsglam.backend.events;

import com.upsglam.backend.common.CurrentUser;
import org.springframework.http.MediaType;
import org.springframework.http.codec.ServerSentEvent;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;
import reactor.core.publisher.Flux;

import java.time.Duration;

/** Stream SSE (text/event-stream) para likes, comentarios, posts y estado de solicitudes. */
@RestController
public class EventController {
    private final EventBus bus;

    public EventController(EventBus bus) { this.bus = bus; }

    @GetMapping(value = "/api/events", produces = MediaType.TEXT_EVENT_STREAM_VALUE)
    public Flux<ServerSentEvent<Object>> events() {
        return CurrentUser.get().flatMapMany(u -> {
            Flux<ServerSentEvent<Object>> data = bus.streamFor(u.id())
                    .map(e -> ServerSentEvent.<Object>builder(e).event(e.type()).build());
            Flux<ServerSentEvent<Object>> ping = Flux.interval(Duration.ofSeconds(15))
                    .map(i -> ServerSentEvent.<Object>builder().comment("ping").build());
            ServerSentEvent<Object> hello = ServerSentEvent.<Object>builder(java.util.Map.of("userId", u.id()))
                    .event("CONNECTED").build();
            return Flux.concat(Flux.just(hello), Flux.merge(data, ping));
        });
    }
}
