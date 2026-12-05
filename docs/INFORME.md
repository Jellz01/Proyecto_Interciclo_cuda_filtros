# Informe — UPSGlam: plataforma móvil de imágenes con procesamiento paralelo en GPU

**Universidad Politécnica Salesiana · Computación Paralela · Período 69 · Grupo K**
Integrantes: _______________ · _______________ · Docente: Ing. Gabriel A. León Paredes, PhD.
Repositorio: _______________ · Evidencias: `loadtest/results/`, `docs/evidencias/`

> Borrador: las secciones marcadas con **[COMPLETAR]** se llenan con datos medidos. No presentar estimaciones como mediciones.

## 1. Objetivo
Integrar kernels propios de procesamiento de imágenes (PyCUDA) en una plataforma social móvil con servicios reactivos y persistencia en Supabase, desplegada con Docker Compose, y validar su funcionamiento, capacidad, estabilidad y tiempos de respuesta mediante pruebas funcionales y pruebas automatizadas de carga, estrés y recuperación.

## 2. Arquitectura
![Arquitectura](arquitectura.png)

| Componente | Responsabilidad |
|---|---|
| App Flutter (APK) | UI: autenticación, perfil, historial, carga y parámetros, estado, original/resultado, guardar, publicar, feed, likes y comentarios en tiempo real. Solo conoce la URL de la API. |
| Backend Spring WebFlux | Integrador: valida identidad (JWT Supabase), valida entrada, registra solicitudes, cola acotada, llama al servicio GPU, persiste resultados/métricas, Storage, publicaciones, SSE. |
| Servicio GPU (FastAPI + PyCUDA) | Valida, ejecuta los kernels propios en un único contexto CUDA, mide con eventos CUDA y devuelve resultado + métricas. |
| Supabase Auth | Registro, sesión, contraseñas, emisión de JWT. |
| Supabase PostgreSQL | Modelo relacional, restricciones e RLS. |
| Supabase Storage | Originales/resultados (privado, URL firmada) y publicaciones (público). |
| Docker Compose | Red `upsglam-net`, comunicación por nombre de servicio, acceso a GPU. |

**Flujo de una solicitud:** APK → `POST /api/processing` → validación (formato real, tamaño, dimensiones, filtro, parámetros) → fila `PENDING` → original a Storage → cola → `PROCESSING` → `POST http://gpu-service:8000/process` → kernels → PNG + métricas → resultado a Storage → `gpu_metrics` → `COMPLETED` → evento SSE → APK consulta `GET /api/processing/{id}` y descarga por URL firmada.

## 3. Modelo relacional
![ER](diagrama_er.png)

Tablas: `profiles` (1:1 con `auth.users`, creada por trigger), `filters`, `processing_requests` (historial; estados enum; idempotencia `UNIQUE(user_id, client_key)`; CHECK de resultado en COMPLETED y error en FAILED/REJECTED), `gpu_metrics` (1:0..1; CHECK `threads_total = ∏bloque·∏grid`; NULL = no disponible), `posts` (`request_id UNIQUE`; trigger que exige solicitud propia y COMPLETED), `likes` (PK compuesta), `comments` (1–500 caracteres). RLS en todas las tablas y en `storage.objects` (carpeta = `auth.uid()`; sin UPDATE → no se sobrescriben objetos). Scripts: `supabase/migrations/`.

## 4. Filtros y efecto institucional UPS
Representación RGB uint8 entrelazada; 1 hilo = 1 píxel; acumulación en `float32`, saturación a [0,255] con redondeo; bordes por replicación (clamp).

| Filtro | Tipo | Parámetros | Coeficientes | Resultado esperado |
|---|---|---|---|---|
| Media | Convolución | `kernel_size` impar 3–21 | k×k, todos 1/k² | Desenfoque |
| Nitidez | Convolución | `strength` s 0.1–5 | [0,−s,0; −s,1+4s,−s; 0,−s,0] (suma 1) | Realce de bordes, zonas planas intactas |
| Laplaciano | Convolución | `neighbors` 4\|8 | [0,1,0;1,−4,1;0,1,0] / [1,1,1;1,−8,1;1,1,1], salida \|·\| | Bordes; zonas planas = 0 |
| Sobel | Convolución (2 máscaras sobre luminancia) | `scale` 0.25–4 | Gx=[−1,0,1;−2,0,2;−1,0,1], Gy=Gxᵀ; √(Gx²+Gy²)·scale | Magnitud de gradiente en grises |
| Relieve | Convolución (luminancia) | `strength` 0.5–3 | [−2,−1,0;−1,1,1;0,1,2]·s + 128 | Efecto en relieve |
| **UPS institucional** | Transformación de color + composición | `intensity`, `logo_opacity`, `logo_position` | Kernel 1: L=0.299R+0.587G+0.114B; t=L/255; duo=(1−t)·azul UPS(0,60,113)+t·dorado UPS(242,169,0); out=(1−i)·orig+i·duo; marco dorado de 2% del lado menor. Kernel 2: alpha blending del logotipo RGBA, a=α/255·opacity, out=(1−a)·out+a·logo en la región del logo | Imagen con identidad cromática UPS, marco y logotipo |

Memoria constante `__constant__ c_mask[21×21]` para las máscaras; Pillow solo lee/escribe imágenes y carga el logotipo.

## 5. Paralelización
- Bloque 16×16×1 (256 hilos, múltiplo de 32). Grid ⌈W/16⌉×⌈H/16⌉×1. Ej.: 1280×720 → grid 80×45 → **921 600 hilos** (= píxeles exactos). 1000×700 → grid 63×44 → 709 632 hilos (los sobrantes no escriben por `if (x>=w||y>=h) return`).
- UPS: 2 lanzamientos (imagen completa + región del logo); `threads_total` suma ambos.
- Transferencias: H2D imagen (+máscara/logo), D2H resultado. `mem_alloc`/`free` por solicitud en `try/finally`.
- Tiempo GPU: `cuda.Event` record antes/después de los kernels + `synchronize()`; excluye transferencias y codificación PNG.
- Concurrencia: un hilo dueño del contexto CUDA ejecuta los kernels en serie; FastAPI y WebFlux atienden muchas conexiones a la vez sin bloquear hilos.
**[COMPLETAR por el compañero si cambia los kernels de las prácticas; justificar y validar cambios]**

## 6. Entorno
**[COMPLETAR]** tabla del README §7 (GPU, CPU, RAM, SO, driver, CUDA, Python, PyCUDA, Java, Docker, Flutter, k6) + configuración para exponer la GPU al contenedor.

## 7. Pruebas funcionales
Las pruebas se automatizaron con `scripts/pruebas_funcionales.sh`, que usa los mismos endpoints que la APK, crea dos usuarios reales en Supabase (A y B) y registra cada comprobación con su valor esperado y obtenido (`docs/evidencias/funcionales_*.txt`). El detalle cronológico, con los fallos encontrados y sus correcciones, está en `docs/BITACORA.txt`.

**Corrida de integración (05/12/2026 23:29, servicio GPU simulado): 52 PASS · 0 FAIL**

| Grupo | Comprobaciones | Resultado |
|---|---|---|
| Autenticación y perfil (F-01, F-02, F-03) | registro, login, credenciales incorrectas → 401, sin token / token inválido → 401, perfil vinculado | 8/8 |
| Entradas inválidas (F-08 a F-11) | archivo falso → 415, 5000×4000 → 422, filtro desconocido → 400, kernel par / fuera de rango / parámetro extra → 400, servicio sigue activo | 7/7 |
| Seis filtros (F-05) | aceptados (202) y completados | 12/12 |
| Duplicados (F-12) | misma `Idempotency-Key` → 200 `duplicate`, mismo `requestId` | 3/3 |
| Aislamiento (F-13) | A (1280×720) y B (5×5) en paralelo reciben su propio resultado; consulta ajena → 403 | 5/5 |
| Publicación, permisos y social (F-04, F-14, F-16) | publicar, URL pública, feed, 409 doble publicación, 403 sobre posts ajenos, likes idempotentes, comentarios, borrado por el dueño | 14/14 |
| Historial (F-17) | solo solicitudes propias | 1/1 |
| Recuperación (F-18) | GPU detenida → FAILED `GPU_SERVICE_UNAVAILABLE`; reiniciada → COMPLETED | 2/2 |

Durante la validación se encontraron y corrigieron dos defectos: (1) `queueWaitMs` negativo porque `queued_at` se registraba después de que el worker iniciaba la solicitud; (2) el login con contraseña incorrecta devolvía 400 (código reenviado de Supabase) en lugar de 401.

**[COMPLETAR con GPU real]** valores conocidos (`test_known_values.py`), uso real de GPU por `request_id` en los registros, métricas bloque/grid/hilos/tiempo persistidas y contrastadas con el log del servicio, y likes/comentarios en tiempo real entre dos sesiones de la APK (capturas).

## 8. Metodología de carga, estrés y recuperación
- Herramienta: k6 (`loadtest/upsglam_load.js`), usuarios autenticados reales (Supabase), mismos endpoints que la APK.
- Escenario fijo: JPEG 1280×720 (108 KB), `mean`, `kernel_size=9`. Justificación: resolución típica de cámara de teléfono reducida; la convolución 9×9 (81 MAC por canal/píxel) es la operación más costosa del catálogo, por lo que el escenario representa la carga GPU más exigente sin depender de imágenes grandes que dominen la red.
- Medida: envío → consultas cada 500 ms → descarga del PNG final (procesamiento completo). Las métricas HTTP de `submit`, `poll` y `download_result` se reportan aparte.
- Etapas: calentamiento (2 VU, 45 s, excluido) · carga 4/8/16 VU × 2 min con 2 min de drenaje entre niveles (repetida 2 veces) · estrés 16→24→32→48→64 VU (1 min por escalón), finaliza si éxito < 50 % o p95 > 120 s · recuperación 4 VU × 2 min tras el estrés.
- Verificación automática: `requestId`, `userId`, dimensiones, filtro, PNG válido y SHA-256 igual al resultado validado (smoke).
- Generador de carga: **[COMPLETAR: equipo, ubicación, red Wi-Fi/cable, latencia ping]**.

## 9. Resultados
**[COMPLETAR con `results/report_*_stages.md` y gráficas `*_etapas.png`, `*_timeline.png`]**

| Etapa | VU | Ventana (s) | Solicitudes | Completadas | Fallidas | Rechazadas | Mediana (ms) | p95 (ms) | Exitosos/s |
|---|---|---|---|---|---|---|---|---|---|
| Carga L1 | 4 | | | | | | | | |
| Carga L2 | 8 | | | | | | | | |
| Carga L3 | 16 | | | | | | | | |
| Estrés | 16→64 | | | | | | | | |
| Recuperación | 4 | | | | | | | | |

Repetición 2 y diferencias: **[COMPLETAR]**. Métricas HTTP separadas: **[COMPLETAR]**.

## 10. Análisis (responder con evidencia; separar hipótesis de conclusiones)
1. Variación de mediana, p95, exitosos/s y errores al aumentar la carga.
2. Límite o degradación observada y componente responsable (comparar `queue_wait_ms`, `gpu_service_ms`, `gpu_time` y tiempo completo; uso de CPU/GPU con `nvidia-smi dmon` y `docker stats`; latencias Supabase en `download_result`).
3. Relación tiempo GPU (eventos CUDA) vs. tiempo completo y colas (`analyze.py --gpu`).
4. Recuperación y correspondencia (errores de correspondencia = 0, hash).
5. Mejora concreta propuesta (p. ej. pinned memory + streams para solapar transferencias, mantener buffers por tamaño, procesar varias imágenes por lote, réplica del servicio GPU) y limitaciones del entorno (Wi-Fi, plan gratuito de Supabase, un único generador de carga).

## 11. Limitaciones
**[COMPLETAR]**

## 12. Conclusiones
**[COMPLETAR]**

## 13. Contribuciones
| Integrante | Contribución |
|---|---|
| (Mac) | App Flutter, backend WebFlux, modelo Supabase (SQL, RLS, Storage), integración, pruebas funcionales y de carga, documentación, APK, informe |
| (PC RTX) | Kernels PyCUDA y efecto UPS, servicio REST Python, CUDA/driver, Docker Compose con GPU, pruebas de procesamiento y concurrencia, registros y métricas GPU |
