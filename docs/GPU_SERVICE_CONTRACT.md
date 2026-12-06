# Contrato: Backend WebFlux ⇄ Servicio GPU (PyCUDA)

El backend llama al servicio **por el nombre del servicio de Docker Compose**: `http://gpu-service:8000` (nunca `localhost`).
La carpeta `gpu-service/` contiene el servicio del compañero (Flask + gunicorn, kernels propios en `gpu-service/app/kernels.cu` vía PyCUDA). El endpoint `POST /process` está implementado en `gpu-service/app/contract.py`, que traduce los códigos de Supabase a los filtros del servicio y usa la misma cola FIFO y el mismo hilo GPU que el resto de la API:

| Código del contrato | Filtro del servicio | Parámetros |
|---|---|---|
| `mean` | `media` | `kernel_size` |
| `sharpen` | `nitidez` | `strength` → `amount` |
| `laplacian` | `laplaciano` | `neighbors` → `variant`, `mode=abs` |
| `sobel` | `sobel` | `scale` |
| `emboss` | `relieve` | `strength` |
| `ups_brand` | `ups` | `intensity`, `logo_opacity`, `logo_position` (+ franja institucional) |

Pruebas: `docker compose exec gpu-service python -m pytest -v` (valores conocidos de cada kernel en GPU + oráculo NumPy + contrato en `tests/test_contract.py`).

## `GET /health`
- `200` → `{"status":"UP","gpu":"NVIDIA GeForce RTX ...","compute_capability":"8.6","driver_version":...,"cuda_version":"12.4","queued":0,"max_queue":16}`
- `503` → `{"status":"GPU_UNAVAILABLE","detail":"..."}` cuando no hay GPU o CUDA no inicializa (**sin fallback a CPU**).

## `POST /process` (multipart/form-data)
| Campo | Tipo | Descripción |
|---|---|---|
| `file` | archivo | PNG o JPEG (el backend ya validó formato real, tamaño y dimensiones) |
| `filter` | texto | `mean` · `sharpen` · `laplacian` · `sobel` · `emboss` · `ups_brand` |
| `params` | texto JSON | parámetros normalizados por el backend (ver tabla) |
| `request_id` | texto UUID | id asignado por el backend; **debe devolverse igual** (verificación de correspondencia) |
| `user_id` | texto UUID | para registros / correlación |

Cabecera adicional: `X-Request-Id: <request_id>`.

### Respuesta exitosa `200`
```json
{
  "request_id": "9b6c…",            // obligatorio, igual al recibido
  "task_id": "uuid interno",         // opcional, para logs del servicio
  "status": "COMPLETED",
  "filter": "mean",
  "width": 1280, "height": 720,
  "block": [16, 16, 1],               // dimensiones de bloque
  "grid": [80, 45, 1],                // dimensiones de grid (lanzamiento principal)
  "threads_total": 921600,            // = prod(block) * prod(grid) sumado en todos los lanzamientos
  "kernel_launches": 1,               // nº de kernels lanzados (ups_brand = 2)
  "gpu_time_ms": 0.8123,              // eventos CUDA (record/synchronize) alrededor de los kernels
  "gpu_name": "NVIDIA GeForce RTX 3060",
  "result_png_base64": "iVBORw0KGgo…" // PNG del resultado, mismo ancho y alto
}
```
El backend valida: `status == "COMPLETED"`, PNG válido, `request_id` coincide. Si `kernel_launches` ≤ 1 y `threads_total ≠ prod(block)·prod(grid)`, el backend guarda `threads_total = NULL` y lo registra (no inventa valores).

### Errores
```json
{"request_id":"…","status":"FAILED","error_code":"INVALID_PARAMS","message":"kernel_size debe ser impar",
 "block":null,"grid":null,"threads_total":null,"gpu_time_ms":null}
```
| HTTP | error_code | Significado | Estado en el backend |
|---|---|---|---|
| 400 | `UNKNOWN_FILTER`, `INVALID_PARAMS`, `EMPTY_FILE` | entrada inválida | FAILED |
| 413 / 415 / 422 | `FILE_TOO_LARGE`, `INVALID_IMAGE_FORMAT`, `CORRUPT_IMAGE`, `IMAGE_DIMENSIONS_EXCEEDED` | imagen inválida | FAILED |
| 500 | `CUDA_ERROR` | fallo durante/después del lanzamiento | FAILED (se guardan las métricas que vengan) |
| 503 | `QUEUE_FULL` | cola GPU llena | **REJECTED** |
| 503 | `GPU_UNAVAILABLE` | sin GPU / sin CUDA | **REJECTED** |
| — | `GPU_TIMEOUT` / `GPU_SERVICE_UNAVAILABLE` | sin respuesta (lo genera el backend) | FAILED |

En fallos anteriores al lanzamiento las métricas van en `null` → quedan como "no disponibles" en `gpu_metrics`.

## Parámetros (idénticos a `supabase/migrations/003_seed_filters.sql`)
| filtro | tipo | parámetros |
|---|---|---|
| `mean` | convolución | `kernel_size` int impar 3–21 (def. 5) |
| `sharpen` | convolución | `strength` float 0.1–5.0 (def. 1.0) |
| `laplacian` | convolución | `neighbors` 4 \| 8 (def. 8) |
| `sobel` | convolución (2 máscaras) | `scale` float 0.25–4.0 (def. 1.0) |
| `emboss` | convolución | `strength` float 0.5–3.0 (def. 1.0) |
| `ups_brand` | transformación de color + composición | `intensity` 0–1 (0.8), `logo_opacity` 0–1 (0.6), `logo_position` bottom_right\|bottom_left\|top_right\|top_left\|center |

Si se cambian códigos o rangos, actualizar **ambos**: la tabla `filters` (SQL) y el servicio.

## Política de concurrencia (servicio GPU)
- gunicorn (1 proceso, 32 hilos) recibe solicitudes concurrentes; un **único hilo dueño del contexto CUDA** ejecuta los kernels **en serie** (FIFO).
- Cola acotada `GPU_MAX_QUEUE` (def. 16, variable `QUEUE_MAX` del contenedor) → `503 QUEUE_FULL` al llenarse.
- El backend añade su propia cola (`PROCESSING_QUEUE_CAPACITY`) y limita los envíos simultáneos al servicio (`PROCESSING_MAX_CONCURRENT`, def. 2): mientras un kernel corre, la siguiente imagen ya se está transfiriendo/decodificando.

## Registros
Cada evento se escribe como una línea JSON en `logs/gpu/gpu-service.jsonl` del host. El `request_id` del backend se guarda como `correlation_id` de la tarea: `task_queued`, `kernel_launch` (por kernel: `block`, `grid`, `threads`) y `task_completed` (`block_dim`, `grid_dim`, `threads_launched`, `gpu_time_ms`, `h2d_ms`, `d2h_ms`) llevan el mismo `task_id`. Buscar con `grep <request_id> logs/gpu/gpu-service.jsonl` → evidencia de **uso real de GPU por solicitud identificable**, contrastable con la tabla `gpu_metrics`.
