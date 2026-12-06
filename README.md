# UPSGlam · Plataforma móvil de imágenes con procesamiento paralelo en GPU

Computación Paralela · UPS · Período 69 · Grupo K

App **Flutter** → backend **Spring WebFlux** → servicio **PyCUDA** (kernels propios en GPU NVIDIA), con **Supabase** (Auth, PostgreSQL, Storage) como servicio externo y **Docker Compose** para el despliegue.

![Arquitectura](docs/arquitectura.png)

## Estructura
```
UPSGlam/
├── Backend_java/            Backend Spring WebFlux (Java 21) + Dockerfile
├── flutter_app_paralella/   App móvil Flutter (APK Android)
├── gpu-service/             Servicio REST Python + kernels PyCUDA + Dockerfile
├── supabase/migrations/     SQL: modelo relacional, RLS, Storage, catálogo de filtros
├── loadtest/                k6: carga, estrés, recuperación + análisis (CSV/JSON/gráficas)
├── tools/gpu-mock/          Mock SIN GPU solo para desarrollo en la Mac (no se evalúa)
├── docs/                    API, contrato GPU, diagramas, pruebas funcionales, informe
├── docker-compose.yml       Despliegue en el servidor con GPU
├── docker-compose.dev-mock.yml
└── .env.example
```

## 1. Configurar Supabase
1. Crear el proyecto en https://supabase.com.
2. **Authentication → Sign In / Providers → Email**: desactivar *Confirm email* (o confirmar los correos manualmente).
3. **SQL Editor**: ejecutar en orden
   `supabase/migrations/001_schema.sql` → `002_security_storage.sql` → `003_seed_filters.sql`
   (crea tablas, restricciones, triggers, RLS, buckets `upsglam-private` / `upsglam-public`, políticas de Storage, publicación Realtime y los 6 filtros). Los scripts son idempotentes.
4. Copiar `.env.example` a `.env` y completar:
   - *Project Settings → API*: `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`.
   - *Connect → Session pooler* (IPv4, puerto 5432): `DB_HOST`, `DB_USER` (`postgres.<ref>`), `DB_PASSWORD`.
   - `SUPABASE_JWT_SECRET` solo si el proyecto usa *Legacy JWT secret*; si está vacío se validan los tokens con las claves JWKS del proyecto.

> La `service_role key` y la contraseña de la BD viven **solo** en `.env` del servidor. La APK no contiene ninguna clave: solo la URL de la API.

## 2. Desplegar en el servidor con GPU (Docker Compose)
Requisitos: driver NVIDIA + Docker con acceso a GPU
- **Linux**: `nvidia-container-toolkit` (`sudo nvidia-ctk runtime configure --runtime=docker && sudo systemctl restart docker`).
- **Windows**: Docker Desktop con backend WSL2 + driver NVIDIA actualizado (la GPU se expone automáticamente a WSL2).

Verificar: `docker run --rm --gpus all nvidia/cuda:12.4.1-base-ubuntu22.04 nvidia-smi`

```bash
cp .env.example .env      # completar
docker compose up -d --build
docker compose ps         # gpu-service (healthy) y backend
curl http://localhost:8080/api/health
docker compose logs -f backend gpu-service
docker compose exec gpu-service python -m pytest -v            # kernels en GPU con valores conocidos + contrato
```
- El backend llama a la GPU con `GPU_SERVICE_URL=http://gpu-service:8000` (**nombre del servicio**, red `upsglam-net`; nunca `localhost`).
- Solo el puerto **8080** necesita ser accesible desde el teléfono. En Windows abrir el puerto en el firewall:
  `netsh advfirewall firewall add rule name="UPSGlam 8080" dir=in action=allow protocol=TCP localport=8080`
- IP del servidor: `ipconfig` (Windows) / `ip a` (Linux). Teléfono y servidor en la misma Wi-Fi.

## 3. App móvil (Flutter)
```bash
cd flutter_app_paralella
flutter pub get
flutter build apk --release --dart-define=API_URL=http://192.168.1.50:8080
# APK: build/app/outputs/flutter-apk/app-release.apk
```
La URL también se cambia desde la app (⚙️ en el login o en Perfil → *Guardar y probar*). Funciones: registro/login/logout, perfil editable, historial con filtro/estado/métricas GPU, carga desde galería o cámara, 6 filtros con parámetros, estado de la solicitud y prevención de duplicados (botón bloqueado + `Idempotency-Key`), original vs. resultado, guardar en galería, publicar, feed cronológico, editar/eliminar publicaciones propias, likes y comentarios en tiempo real (SSE).

## 4. Desarrollo en la Mac (sin GPU)
- **Backend contra la GPU real del compañero**: `cd Backend_java && set -a && source ../.env && set +a && GPU_SERVICE_URL=http://<IP-PC>:8000 mvn spring-boot:run` (el compose del compañero publica el 8000 para esto).
- **Sin GPU disponible**: `docker compose -f docker-compose.dev-mock.yml up --build` usa `tools/gpu-mock` (marca `gpu_name="MOCK-SIN-GPU"`, métricas `null`). **No se usa en la evaluación.**

## 5. Pruebas
- Funcionales: `docs/PRUEBAS_FUNCIONALES.md` (plantilla con entradas, pasos, esperado, obtenido, evidencia). Imágenes inválidas en `loadtest/data/`.
- Carga / estrés / recuperación (k6, `brew install k6`):
```bash
cd loadtest
BASE_URL=http://<IP>:8080 python3 create_users.py 20      # usuarios de prueba (vía API)
k6 run -e MODE=smoke -e BASE_URL=http://<IP>:8080 upsglam_load.js            # imprime SHA256 de referencia
BASE_URL=http://<IP>:8080 REF_SHA256=<hash> ./run_all.sh                      # warmup+3 niveles x2, estrés, recuperación, análisis
```
Escenario fijo: `escenario_1280x720.jpg`, filtro `mean`, `kernel_size=9` (convolución 81 coeficientes/píxel: carga GPU representativa y HD típica de un teléfono). Se mide **envío → consultas → descarga del PNG final**; `202` no cuenta como completado. Las métricas HTTP (submit/poll/download) se reportan aparte. Después: ejecutar `loadtest/sql/export_gpu_metrics.sql` en Supabase, guardar como `results/gpu_metrics_export.csv` y `python3 analyze.py results/raw_*.csv --gpu results/gpu_metrics_export.csv`.

## 6. Decisiones técnicas clave
- **No bloqueo (WebFlux)**: Netty + `WebClient` (Supabase Auth/Storage y servicio GPU) + **R2DBC** (PostgreSQL). La única operación bloqueante (leer cabecera de la imagen con ImageIO) corre en `Schedulers.boundedElastic()`. Las esperas a la GPU no ocupan hilos: la cola es un `Sinks.Many` consumido con `flatMap(…, PROCESSING_MAX_CONCURRENT)`; timeouts de conexión/respuesta configurables (`GPU_TIMEOUT_SECONDS`).
- **Política de solicitudes simultáneas**: cola acotada en el backend (`PROCESSING_QUEUE_CAPACITY`, rechazo `429 QUEUE_FULL` registrado como `REJECTED`) + máximo `PROCESSING_MAX_CONCURRENT` envíos al servicio GPU, que ejecuta kernels **en serie** con un único contexto CUDA y su propia cola (`503 QUEUE_FULL`). Concurrencia de atención ≠ kernels simultáneos.
- **Aislamiento**: cada solicitud tiene UUID propio; rutas de Storage `{user_id}/{request_id}/…`; el servicio GPU debe devolver el mismo `request_id`; toda consulta filtra por propietario (403 si es ajena) y RLS protege acceso directo.
- **Fallos**: entradas inválidas se rechazan antes de la GPU (mensajes claros); fallos de GPU/timeout → `FAILED` con `error_code`; métricas no disponibles quedan `NULL` (nunca inventadas); al reiniciar, solicitudes en curso pasan a `FAILED BACKEND_RESTART`. El servicio sigue atendiendo (prueba de recuperación).
- **Archivos temporales y fallidos**: el backend no escribe a disco (bytes en memoria, límite `MAX_IMAGE_BYTES`); multipart > 16 MB se rechaza. El original se guarda en `upsglam-private` antes de procesar (evidencia del historial aunque falle); si falla, no se sube resultado. La copia pública se crea solo al publicar y se elimina al borrar el post.
- **Métricas GPU**: bloque, grid, hilos (= ∏bloque · ∏grid, verificado por CHECK), lanzamientos, tiempo con eventos CUDA y sincronización, nombre de GPU → tabla `gpu_metrics`, logs `PROCESS requestId=…` (backend) y `logs/gpu/gpu-service.jsonl` (servicio, `correlation_id` = `requestId`).

## 7. Entorno (completar en el servidor)
| Componente | Versión |
|---|---|
| GPU / VRAM | `nvidia-smi` |
| CPU / RAM | |
| Sistema operativo | |
| Controlador NVIDIA | |
| CUDA (imagen `nvidia/cuda:13.4.3-cudnn-devel-ubuntu24.04`) | 13.4 |
| Python / PyCUDA | 3.12 / 2026.1 |
| Java / Spring Boot | 21 / 3.4.1 |
| Flutter / Dart | `flutter --version` |
| Docker / Compose | `docker version` |
| k6 | `k6 version` |

Documentación: [API](docs/API.md) · [Contrato GPU](docs/GPU_SERVICE_CONTRACT.md) · [Pruebas funcionales](docs/PRUEBAS_FUNCIONALES.md) · [Informe](docs/INFORME.md) · [Diagrama ER](docs/diagrama_er.png)
