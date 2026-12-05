# Validación funcional — UPSGlam

Completar las columnas **Obtenido** y **Evidencia** (captura, línea de log, fila de BD) al ejecutar. Guardar capturas en `docs/evidencias/` con el ID de la prueba (ej. `F-07_rechazo_formato.png`).

| ID | Prueba | Entrada / pasos | Esperado | Obtenido | Evidencia |
|---|---|---|---|---|---|
| F-01 | Registro | APK → Regístrate (correo, contraseña, usuario) | Sesión iniciada; fila en `profiles` creada por trigger | | |
| F-02 | Login / logout | Entrar; luego Perfil → salir | Token válido; tras logout vuelve al login y `/api/auth/logout` 200 | | |
| F-03 | Operación sin token | `curl http://IP:8080/api/me` | 401 `UNAUTHORIZED` | | |
| F-04 | Flujo completo | APK: login → galería → `ups_brand` → Procesar → ver original/resultado → Guardar → Publicar → Feed | Estado COMPLETED, imagen en galería, post visible en el feed | | |
| F-05 | Seis filtros | Procesar la misma imagen con mean, sharpen, laplacian, sobel, emboss, ups_brand | 6 resultados coherentes con la descripción de cada filtro | | |
| F-06 | Valores conocidos GPU | `docker compose exec gpu-service python3 test_known_values.py` | "TODAS LAS PRUEBAS… PASARON" (media, laplaciano, nitidez, sobel, emboss, UPS: región y regla de mezcla) | | |
| F-07 | Uso real de GPU | Procesar y buscar el `requestId` en `docker compose logs backend` y `logs/gpu/gpu_requests.log` | Misma solicitud con block, grid, hilos, gpu_time_ms y nombre de GPU | | |
| F-08 | Archivo no válido | `curl -H "Authorization: Bearer $T" -F file=@loadtest/data/no_es_imagen.png -F filter=mean http://IP:8080/api/processing` | 415 `INVALID_IMAGE_FORMAT`; servicio sigue respondiendo | | |
| F-09 | Imagen fuera de límites | `-F file=@loadtest/data/demasiado_grande_5000x4000.png -F filter=mean` | 422 `IMAGE_DIMENSIONS_EXCEEDED` | | |
| F-10 | Filtro desconocido | `-F file=@loadtest/data/escenario_1280x720.jpg -F filter=blur` | 400 `UNKNOWN_FILTER` | | |
| F-11 | Parámetros no permitidos | `-F filter=mean -F 'params={"kernel_size":4}'` y `'params={"x":1}'` | 400 `INVALID_PARAMS` con detalle | | |
| F-12 | Envío duplicado | Mismo `-H "Idempotency-Key: abc"` dos veces | 2.º envío 200 con `duplicate:true`, mismo `requestId` | | |
| F-13 | Aislamiento | Usuarios A y B envían imágenes distintas a la vez (dos teléfonos o `k6 MODE=smoke`) | Cada uno recibe su propio resultado; `GET /api/processing/{id de A}` con token de B → 403 | | |
| F-14 | Permisos posts | B intenta `PATCH`/`DELETE /api/posts/{post de A}` | 403 `FORBIDDEN`; A sí puede | | |
| F-15 | Permisos Storage | B usa anon key para borrar `upsglam-private/<uid A>/…` | Denegado por política RLS de Storage | | |
| F-16 | Likes y comentarios en tiempo real | Dos sesiones abiertas en el feed; A da like/comenta | B ve contador y comentario actualizados sin recargar | | |
| F-17 | Historial y métricas | Perfil/Historial; consulta `select * from gpu_metrics where request_id='…'` | Asociación correcta usuario/filtro/imágenes; bloque, grid, hilos, tiempo GPU, estado; coincide con logs | | |
| F-18 | Recuperación tras fallo | `docker compose stop gpu-service` → procesar → `start` → procesar | 1.º FAILED (`GPU_SERVICE_UNAVAILABLE`) sin presentarse como exitoso; 2.º COMPLETED | | |
| F-19 | Cola llena | `PROCESSING_QUEUE_CAPACITY=2` y ráfaga de envíos | 429 `QUEUE_FULL`, estado REJECTED, métricas no disponibles | | |
| F-20 | Otro dispositivo | Teléfono en la misma red con URL `http://IP-servidor:8080` | Demo completa desde la APK | | |

### Consultas útiles (SQL Editor)
```sql
-- últimas solicitudes con métricas
select r.id, p.username, r.filter_code, r.status, r.error_code, m.block_x, m.block_y, m.grid_x, m.grid_y,
       m.threads_total, m.gpu_time, m.gpu_name, r.total_ms
from processing_requests r join profiles p on p.id=r.user_id left join gpu_metrics m on m.request_id=r.id
order by r.created_at desc limit 20;
```
