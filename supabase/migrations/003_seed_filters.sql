-- =====================================================================
-- UPSGlam · Catálogo de los seis filtros/efectos GPU
-- IMPORTANTE: los "code" deben coincidir EXACTAMENTE con los que acepta el
-- servicio PyCUDA (ver docs/GPU_SERVICE_CONTRACT.md). El backend valida los
-- parámetros contra params_schema antes de enviar la imagen a la GPU.
-- =====================================================================
insert into public.filters (code, name, description, kind, params_schema, sort_order) values
('mean', 'Media (desenfoque)',
 'Convolución con máscara NxN de coeficientes 1/(N*N). Bordes: replicación (clamp) del píxel más cercano.',
 'CONVOLUTION',
 '{"kernel_size":{"type":"int","min":3,"max":21,"odd":true,"default":5}}', 1),

('sharpen', 'Nitidez',
 'Convolución 3x3: centro 1+4k, vecinos ortogonales -k, esquinas 0 (k = strength). Resultado recortado a [0,255]. Bordes: clamp.',
 'CONVOLUTION',
 '{"strength":{"type":"float","min":0.1,"max":5.0,"default":1.0}}', 2),

('laplacian', 'Laplaciano',
 'Convolución laplaciana: 4 vecinos [0,1,0;1,-4,1;0,1,0] u 8 vecinos [1,1,1;1,-8,1;1,1,1]. Se reporta |valor| recortado a [0,255]. Bordes: clamp.',
 'CONVOLUTION',
 '{"neighbors":{"type":"enum","values":[4,8],"default":8}}', 3),

('sobel', 'Bordes Sobel',
 'Dos convoluciones 3x3 (Gx, Gy) y magnitud sqrt(Gx^2+Gy^2)*scale, recortada a [0,255]. Bordes: clamp.',
 'CONVOLUTION',
 '{"scale":{"type":"float","min":0.25,"max":4.0,"default":1.0}}', 4),

('emboss', 'Relieve (emboss)',
 'Convolución 3x3 direccional [-2,-1,0;-1,1,1;0,1,2]*strength + 128 (offset), en escala de grises. Bordes: clamp.',
 'CONVOLUTION',
 '{"strength":{"type":"float","min":0.5,"max":3.0,"default":1.0}}', 5),

('ups_brand', 'Efecto institucional UPS',
 'Transformación de color + composición en GPU: luminancia -> duotono azul UPS (#003C71) / dorado UPS (#F2A900) mezclado con el original según intensity; luego alpha blending del logotipo UPS (cargado con biblioteca, compuesto en kernel propio) en la posición indicada con logo_opacity; marco institucional de 2% del lado menor.',
 'COMPOSITION',
 '{"intensity":{"type":"float","min":0.0,"max":1.0,"default":0.8},"logo_opacity":{"type":"float","min":0.0,"max":1.0,"default":0.6},"logo_position":{"type":"enum","values":["bottom_right","bottom_left","top_right","top_left","center"],"default":"bottom_right"}}', 6)
on conflict (code) do update set name = excluded.name, description = excluded.description,
  kind = excluded.kind, params_schema = excluded.params_schema, sort_order = excluded.sort_order, enabled = true;
