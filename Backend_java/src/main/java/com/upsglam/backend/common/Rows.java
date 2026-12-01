package com.upsglam.backend.common;

import io.r2dbc.spi.Row;

import java.time.OffsetDateTime;
import java.util.UUID;

/** Utilidades para leer columnas R2DBC sin NPE. */
public final class Rows {
    private Rows() {}

    public static UUID uuid(Row r, String c) { return r.get(c, UUID.class); }
    public static String str(Row r, String c) { return r.get(c, String.class); }
    public static Integer integer(Row r, String c) { return r.get(c, Integer.class); }
    public static Long lng(Row r, String c) { Object o = r.get(c); return o instanceof Number n ? n.longValue() : null; }
    public static Double dbl(Row r, String c) { Object o = r.get(c); return o instanceof Number n ? n.doubleValue() : null; }
    public static Boolean bool(Row r, String c) { return r.get(c, Boolean.class); }
    public static OffsetDateTime ts(Row r, String c) { return r.get(c, OffsetDateTime.class); }
}
