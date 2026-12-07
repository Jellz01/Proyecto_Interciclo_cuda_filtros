-- =====================================================================
-- UPSGlam · Agrega el filtro Neón al catálogo (ya existía en el servicio GPU).
-- Los rangos coinciden con gpu-service/app/filters.py ("neon").
-- =====================================================================
insert into public.filters (code, name, description, kind, params_schema, sort_order) values
('neon', 'Neón',
 'Bordes de color (Sobel por canal) + brillo (desenfoque gaussiano de los bordes) sobre la imagen oscurecida.',
 'CONVOLUTION',
 '{"intensity":{"type":"float","min":0.5,"max":4.0,"default":1.5},"glow":{"type":"int","min":1,"max":10,"default":4},"glow_strength":{"type":"float","min":0.0,"max":3.0,"default":1.5},"background":{"type":"float","min":0.0,"max":0.6,"default":0.15}}', 7)
on conflict (code) do update set name = excluded.name, description = excluded.description,
  kind = excluded.kind, params_schema = excluded.params_schema, sort_order = excluded.sort_order, enabled = true;
