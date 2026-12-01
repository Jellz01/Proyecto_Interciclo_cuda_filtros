package com.upsglam.backend.config;

import org.springframework.boot.context.properties.ConfigurationProperties;

@ConfigurationProperties(prefix = "upsglam")
public record AppProperties(Supabase supabase, Gpu gpu, Processing processing) {

    public record Supabase(String url, String anonKey, String serviceRoleKey, String jwtSecret,
                           String privateBucket, String publicBucket, int signedUrlSeconds) {
        public String authUrl() { return trim(url) + "/auth/v1"; }
        public String storageUrl() { return trim(url) + "/storage/v1"; }
        private static String trim(String u) { return u.endsWith("/") ? u.substring(0, u.length() - 1) : u; }
    }

    public record Gpu(String baseUrl, int timeoutSeconds) {}

    public record Processing(int maxConcurrent, int queueCapacity, long maxImageBytes,
                             int maxWidth, int maxHeight, int minSide) {}
}
