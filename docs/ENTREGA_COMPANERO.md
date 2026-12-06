# UPSGlam · Traspaso al compañero (PC con NVIDIA RTX)

**Fecha:** 06/12/2026 · **Cierre de la tarea:** lunes 07/12/2026, 17:59
**Repositorio:** https://github.com/Jellz01/Proyecto_Interciclo_cuda_filtros
**Presentación (diapositivas):** https://claude.ai/artifact/NPtrJ1p8C7jfVYoPR7VLfH

Este documento resume lo que se hizo en la Mac, lo que ya se probó con sus resultados y **lo que falta en tu PC** para cumplir la rúbrica. El detalle cronológico de cada prueba, error y corrección está en `docs/BITACORA.txt`.

---

## 1. Lo que ya está hecho

| Componente | Dónde está | Estado |
|---|---|---|
| Modelo relacional en Supabase: 7 tablas, PK/FK, CHECK, triggers, RLS, buckets y políticas de Storage, 6 filtros | `supabase/migrations/001..003` | ✅ Ejecutado en el proyecto real `APP_Interciclo` |
| Backend Spring WebFlux: Auth Supabase (JWT ES256/JWKS), validación de entradas, cola acotada, cliente GPU, Storage, métricas, posts, likes, comentarios, SSE en tiempo real | `Backend_java/` | ✅ Compila y funciona |
| App Flutter: login/registro, perfil, historial, 6 filtros con parámetros, estado, guardar, publicar, feed, likes y comentarios en tiempo real, URL configurable, diseño "glass" | `flutter_app_paralella/` | ✅ Probada en emulador Android 15 |
| APK | `flutter_app_paralella/build/app/outputs/flutter-apk/app-release.apk` | ✅ Generada (hay que regenerarla con tu IP al final) |
| **Servicio GPU de referencia** (FastAPI + PyCUDA, 6 kernels propios en CUDA C, efecto UPS, eventos CUDA, cola, logs por `request_id`) | `gpu-service/` | ⚠️ **Escrito pero NUNCA ejecutado en una GPU real.** Te toca probarlo |
| Contrato backend ⇄ GPU | `docs/GPU_SERVICE_CONTRACT.md` | ✅ |
| Docker Compose: red `upsglam-net`, backend llama a `http://gpu-service:8000` por nombre de servicio, GPU reservada | `docker-compose.yml` | ⚠️ Falta levantarlo en tu PC |
| Mock sin GPU (solo para desarrollo en la Mac) | `tools/gpu-mock/` | ✅ No se usa como evidencia |
| Pruebas funcionales automatizadas (52 comprobaciones) | `scripts/pruebas_funcionales.sh` | ✅ 52/52 con el mock |
| Pruebas de carga k6 + análisis (CSV/JSON/gráficas) | `loadtest/` | ✅ Ensayo con el mock; falta la corrida oficial con GPU |
| Documentación: README, API, diagramas ER y de arquitectura, pruebas, borrador del informe, bitácora | `README.md`, `docs/` | ✅ Con secciones **[COMPLETAR]** que dependen de la GPU |
| Diapositivas (15) | enlace arriba | ✅ Con `[__]` en resultados y hallazgos |

---

## 2. Resultados obtenidos hasta ahora (con el mock, en la Mac)

### 2.1 Pruebas funcionales: 52 PASS · 0 FAIL
Evidencia: `docs/evidencias/funcionales_20261205_232958.txt`

| Grupo | Resultado |
|---|---|
| Registro, login, credenciales incorrectas → 401, perfil vinculado | 6/6 |
| Sin token o token inválido → 401 | 2/2 |
| Archivo falso → 415 · 5000×4000 → 422 · filtro desconocido → 400 · parámetros inválidos → 400 · el servicio sigue activo | 7/7 |
| Los 6 filtros aceptados y completados | 12/12 |
| `Idempotency-Key` duplicada → mismo `requestId` | 3/3 |
| Aislamiento: 2 usuarios en paralelo, cada uno recibe lo suyo; ajeno → 403 | 5/5 |
| Publicar, feed, 409 por doble publicación, 403 sobre posts ajenos, likes y comentarios | 14/14 |
| Historial solo con solicitudes propias | 1/1 |
| Recuperación: GPU caída → `FAILED GPU_SERVICE_UNAVAILABLE`; reiniciada → `COMPLETED` | 2/2 |

Defectos encontrados y corregidos: `queueWaitMs` salía negativo (orden de las marcas de tiempo) y el login con contraseña incorrecta devolvía 400 en vez de 401.

### 2.2 Ensayo de carga k6 (mock; NO es la evidencia final)
Escenario: JPEG 1280×720, filtro `mean`, `kernel_size=9`. 0 errores, 0 rechazos, 0 errores de correspondencia.

| Usuarios | Solicitudes | Mediana completa | p95 | Exitosos/s | Espera en cola |
|---|---|---|---|---|---|
| 4 | 29 | 4.2 s | 5.7 s | 0.88 | 0.23 s |
| 8 | 47 | 5.2 s | 8.2 s | 1.38 | 1.08 s |
| 16 | 56 | 10.2 s | 12.9 s | 1.40 | 5.95 s |

**Hipótesis a confirmar con la GPU real:** el rendimiento se satura en unos 1.4 procesamientos/s aunque el servicio de procesamiento tarda siempre ~0.5 s. El tiempo extra está en la cola y en las operaciones con Supabase (subida del resultado y escrituras remotas), no en el cálculo.

---

## 3. Lo que falta: TU PARTE (PC con NVIDIA)

### Paso 1 — Preparar Docker con GPU (unos 30 min)
**Windows:** instala el driver NVIDIA más reciente y Docker Desktop (backend **WSL2**, activado por defecto).
**Linux:** instala Docker y `nvidia-container-toolkit`, luego `sudo nvidia-ctk runtime configure --runtime=docker && sudo systemctl restart docker`.

Verifica que Docker ve la GPU:
```
docker run --rm --gpus all nvidia/cuda:12.4.1-base-ubuntu22.04 nvidia-smi
```
Debe mostrar tu RTX. **Guarda captura** (evidencia del entorno).

### Paso 2 — Obtener el código y el `.env`
```
git clone https://github.com/Jellz01/Proyecto_Interciclo_cuda_filtros.git
cd Proyecto_Interciclo_cuda_filtros
```
Pide el archivo **`.env`** a tu compañero por **mensaje privado**: tiene claves secretas y **no está en GitHub**. Cópialo en la raíz del proyecto, al lado de `docker-compose.yml`.

Si el `nvidia-smi` del Paso 1 muestra una "CUDA Version" menor que 12.4, cambia la primera línea de `gpu-service/Dockerfile` por una imagen `nvidia/cuda:<tu versión>-devel-ubuntu22.04`.

### Paso 3 — Logo oficial UPS
Coloca el logotipo de la UPS como **`gpu-service/assets/logo_ups.png`** (PNG con fondo transparente). Si no existe, el servicio usa un emblema "UPS" de respaldo con los colores institucionales.

### Paso 4 — Levantar todo
```
docker compose up -d --build
docker compose ps
docker compose logs gpu-service | tail -20
curl http://localhost:8000/health
curl http://localhost:8080/api/health
```
- `gpu-service` debe quedar **healthy** y `/health` debe mostrar el nombre de tu GPU.
- Si `/health` dice `GPU_UNAVAILABLE`, revisa el Paso 1. El servicio **no** usa CPU como respaldo, por diseño.

### Paso 5 — Abrir el puerto y pasar tu IP
- **Windows** (PowerShell como administrador):
  ```
  netsh advfirewall firewall add rule name="UPSGlam 8080" dir=in action=allow protocol=TCP localport=8080
  ```
  Tu IP: `ipconfig` → "Dirección IPv4" (ej. `192.168.1.50`).
- **Linux:** `ip a`, y si usas ufw: `sudo ufw allow 8080`.
- **Pasa tu IP a tu compañero.** La Mac y los teléfonos deben estar en la **misma red Wi-Fi**.

### Paso 6 — Pruebas de valores conocidos en GPU (Criterio 1)
```
docker compose exec gpu-service python3 test_known_values.py
```
Debe terminar con **"TODAS LAS PRUEBAS DE VALORES CONOCIDOS PASARON"**. Verifica media, laplaciano, nitidez, Sobel, relieve y la región y la regla de mezcla del efecto UPS. **Guarda captura.**

Si algo falla, revisa `gpu-service/kernels.py`. Puedes reemplazar los kernels por los de tus prácticas, siempre que mantengas los nombres de filtros y la respuesta JSON de `docs/GPU_SERVICE_CONTRACT.md`.

### Paso 7 — Evidencia de uso real de GPU (Criterio 1)
Cuando tu compañero procese imágenes:
```
docker compose logs backend | grep "PROCESS requestId"
cat logs/gpu/gpu_requests.log
```
El mismo `request_id` debe aparecer en ambos, con `block`, `grid`, `threads_total` y `gpu_time_ms`. **Guarda captura** de una línea de cada uno con el mismo id.

### Paso 8 — Tabla de entorno (Criterio 4)
Completa esta tabla y pásala (va en `README.md` §7 y en el informe):

| Componente | Comando | Valor |
|---|---|---|
| GPU / VRAM | `nvidia-smi` | |
| Driver NVIDIA / CUDA | `nvidia-smi` | |
| CPU | Administrador de tareas / `lscpu` | |
| RAM | | |
| Sistema operativo | | |
| Docker / Compose | `docker version`, `docker compose version` | |
| Python / PyCUDA (contenedor) | `docker compose exec gpu-service python3 -c "import pycuda,sys;print(sys.version, pycuda.VERSION)"` | |

### Paso 9 — Revisar la sección "Paralelización" del informe
En `docs/INFORME.md` §4 y §5: bloques 16×16, grid ⌈W/16⌉×⌈H/16⌉, límites, tipos, memoria constante para la máscara, transferencias y eventos CUDA. Si cambias los kernels, actualiza esa sección. **En la defensa cada uno debe explicarla.**

---

## 4. Lo que hace tu compañero (Mac) cuando le pases tu IP

1. Pruebas funcionales contra la GPU real:
   `BASE_URL=http://TU_IP:8080 GPU_STOP_CMD=... ./scripts/pruebas_funcionales.sh`
2. Pruebas de carga oficiales (unos 40 min). **No uses tu PC mientras corren**, para no alterar las mediciones:
   ```
   cd loadtest
   BASE_URL=http://TU_IP:8080 python3 create_users.py 20
   k6 run -e MODE=smoke -e BASE_URL=http://TU_IP:8080 upsglam_load.js        # copia el SHA256
   BASE_URL=http://TU_IP:8080 REF_SHA256=<hash> ./run_all.sh
   ```
3. Exportar `loadtest/sql/export_gpu_metrics.sql` desde Supabase y correr `analyze.py --gpu`.
4. APK final: `flutter build apk --release --dart-define=API_URL=http://TU_IP:8080`.

---

## 5. Checklist de la rúbrica

| Criterio | Pts | Qué falta | Quién |
|---|---|---|---|
| 1. PyCUDA | 5 | Docker con GPU, `test_known_values.py`, logs por `request_id`, explicar paralelización | **Compañero** |
| 2. Validación y rendimiento | 4 | Funcionales y k6 oficiales con GPU real, análisis con `gpu_time` | Mac, con el servidor arriba |
| 3. Integración | 4 | Demo con GPU real; tiempo real entre 2 sesiones (video) | Ambos |
| 4. Despliegue | 2 | `docker compose up` con GPU, tabla de entorno, acceso desde otro dispositivo | **Compañero** |
| 5. Presentación y defensa | 5 | Nombres en las diapositivas, completar resultados, ensayar | Ambos |
| Entrega AVAC | — | Informe PDF + diapositivas + APK | Mac |

**Orden sugerido:** Pasos 1→5 hoy, para que se puedan correr las pruebas de carga; luego 6–8; al final, informe, diapositivas y ensayo de la defensa juntos.

## 6. Datos útiles
- Usuarios de demo: `joseph@upsglam.test` y `fabian@upsglam.test`, contraseña `UpsGlam2026`.
- 20 usuarios de carga: `loadtest001…020@upsglam.test`.
- Supabase: proyecto `APP_Interciclo`. Las claves están en el `.env`, nunca en GitHub ni en la APK.
- Si algo falla: `docker compose logs -f backend gpu-service`.
