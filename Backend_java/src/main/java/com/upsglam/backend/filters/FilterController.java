package com.upsglam.backend.filters;

import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;
import reactor.core.publisher.Flux;

@RestController
@RequestMapping("/api/filters")
public class FilterController {
    private final FilterService filters;

    public FilterController(FilterService filters) { this.filters = filters; }

    @GetMapping
    public Flux<FilterService.FilterDto> list() { return filters.list(); }
}
