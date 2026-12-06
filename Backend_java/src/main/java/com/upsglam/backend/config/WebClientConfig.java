package com.upsglam.backend.config;

import io.netty.channel.ChannelOption;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.http.client.reactive.ReactorClientHttpConnector;
import org.springframework.web.reactive.function.client.ExchangeStrategies;
import org.springframework.web.reactive.function.client.WebClient;
import reactor.netty.http.client.HttpClient;
import reactor.netty.resources.ConnectionProvider;

import java.time.Duration;

@Configuration
public class WebClientConfig {

    private static ExchangeStrategies bigBuffers() {
        return ExchangeStrategies.builder()
                .codecs(c -> c.defaultCodecs().maxInMemorySize(128 * 1024 * 1024)) // PNG base64 de hasta 4096x4096
                .build();
    }

    /** Cliente para Supabase Auth y Storage (servicio externo). */
    @Bean("supabaseWebClient")
    WebClient supabaseWebClient(WebClient.Builder builder) {
        var pool = ConnectionProvider.builder("supabase").maxConnections(100)
                .pendingAcquireMaxCount(1000).maxIdleTime(Duration.ofSeconds(30)).build();
        var http = HttpClient.create(pool)
                .option(ChannelOption.CONNECT_TIMEOUT_MILLIS, 10_000)
                .responseTimeout(Duration.ofSeconds(60));
        return builder.clone().clientConnector(new ReactorClientHttpConnector(http))
                .exchangeStrategies(bigBuffers()).build();
    }

    /** Cliente para el servicio PyCUDA (nombre de servicio Docker Compose). */
    @Bean("gpuWebClient")
    WebClient gpuWebClient(WebClient.Builder builder, AppProperties props) {
        var pool = ConnectionProvider.builder("gpu").maxConnections(50)
                .pendingAcquireMaxCount(500).maxIdleTime(Duration.ofSeconds(30)).build();
        var http = HttpClient.create(pool)
                .option(ChannelOption.CONNECT_TIMEOUT_MILLIS, 5_000)
                .responseTimeout(Duration.ofSeconds(props.gpu().timeoutSeconds()));
        return builder.clone().baseUrl(props.gpu().baseUrl())
                .clientConnector(new ReactorClientHttpConnector(http))
                .exchangeStrategies(bigBuffers()).build();
    }
}
