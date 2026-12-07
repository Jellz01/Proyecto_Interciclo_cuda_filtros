-- =====================================================================
-- UPSGlam · Agrega el filtro Óleo (Kuwahara) al catálogo (ya existía en el servicio GPU).
-- Los rangos coinciden con gpu-service/app/filters.py ("oleo").
-- Ejecutar en Supabase > SQL Editor. La app lo muestra al recargar la pantalla Crear.
-- =====================================================================
insert into public.filters (code, name, description, kind, params_schema, sort_order) values
('oleo', 'Óleo',
 'Filtro de Kuwahara a color: cada píxel toma el color medio del cuadrante vecino de menor varianza. Aspecto de pintura que conserva bordes.',
 'TRANSFORM',
 '{"radius":{"type":"int","min":2,"max":8,"default":4}}', 8)
on conflict (code) do update set name = excluded.name, description = excluded.description,
  kind = excluded.kind, params_schema = excluded.params_schema, sort_order = excluded.sort_order, enabled = true;
