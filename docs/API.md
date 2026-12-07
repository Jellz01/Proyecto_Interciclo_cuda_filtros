# API REST del backend UPSGlam (Spring WebFlux)

Base: `http://<IP-servidor>:8080`. Autenticación: `Authorization: Bearer <accessToken>` (JWT de Supabase Auth, validado en cada operación protegida: firma JWKS/HS256, emisor, expiración y rol `authenticated`).

Formato de error (todos los endpoints):
```json
{"timestamp":"2026-12-05T22:10:00-05:00","status":400,"code":"INVALID_PARAMS","message":"Parámetros no permitidos para el filtro 'mean'","path":"/api/processing","details":["kernel_size debe ser impar"]}
```

## Autenticación (delegada a Supabase Auth)
| Método | Ruta | Cuerpo | Respuesta |
|---|---|---|---|
| POST | `/api/auth/register` | `{email, password(6-72), username(3-30, [a-zA-Z0-9_.]), fullName?}` | `200 {accessToken, refreshToken, expiresIn, userId, email, emailConfirmationRequired}` · `400 AUTH_*` · `429` |
| POST | `/api/auth/login` | `{email, password}` | `200` sesión · `401 AUTH_INVALID_CREDENTIALS` |
| POST | `/api/auth/refresh` | `{refreshToken}` | `200` sesión nueva |
| POST | `/api/auth/logout` 🔒 | — | `200 {loggedOut:true}` (revoca la sesión en Supabase) |

## Perfil
| Método | Ruta | Descripción |
|---|---|---|
| GET | `/api/me` 🔒 | `{id, username, fullName, bio, avatarUrl, email, postCount, requestCount, completedCount, createdAt}` |
| PATCH | `/api/me` 🔒 | `{username?, fullName?, bio?}` → perfil · `409 USERNAME_TAKEN` |
| GET | `/api/users/{id}` 🔒 | perfil público |

## Filtros
| GET | `/api/filters` 🔒 | `[{code, name, description, kind, paramsSchema}]` |
|---|---|---|

## Procesamiento GPU
### `POST /api/processing` 🔒 (multipart/form-data)
Campos: `file` (PNG/JPEG), `filter` (código), `params` (JSON, opcional). Cabecera opcional `Idempotency-Key` (evita envíos duplicados).

| Código | Cuándo | Cuerpo |
|---|---|---|
| **202** | aceptada y encolada | `{requestId, status:"PENDING", statusUrl, queuePosition}` |
| 200 | misma `Idempotency-Key` ya enviada | solicitud existente + `duplicate:true` |
| 400 | `MISSING_FILE`, `MISSING_FILTER`, `UNKNOWN_FILTER`, `INVALID_PARAMS`, `EMPTY_FILE`, `IMAGE_TOO_SMALL` | error |
| 413 | `FILE_TOO_LARGE` (> `MAX_IMAGE_BYTES`) | error |
| 415 | `INVALID_IMAGE_FORMAT` (firma no PNG/JPEG), `CORRUPT_IMAGE` | error |
| 422 | `IMAGE_DIMENSIONS_EXCEEDED` (> `MAX_IMAGE_WIDTH`×`MAX_IMAGE_HEIGHT`) | error |
| **429** | `QUEUE_FULL` (cola del backend llena) | `{requestId, status:"REJECTED", code, message, retryAfterSeconds}` |
| 502 | `STORAGE_ERROR` | error |

### `GET /api/processing/{id}` 🔒 (solo el propietario; otro usuario → 403)
```json
{
  "requestId":"…","userId":"…","filter":"mean","filterName":"Media (desenfoque)","params":{"kernel_size":9},
  "status":"COMPLETED","width":1280,"height":720,"mime":"image/jpeg","bytes":107742,
  "originalUrl":"https://…/storage/v1/object/sign/upsglam-private/<uid>/<id>/original.jpg?token=…",
  "resultUrl":"https://…/storage/v1/object/sign/upsglam-private/<uid>/<id>/result.png?token=…",
  "error":null,
  "timings":{"createdAt":"…","queuedAt":"…","startedAt":"…","finishedAt":"…","queueWaitMs":3.1,"gpuServiceMs":142.7,"totalMs":610.2},
  "gpuMetrics":{"status":"COMPLETED","block":[16,16,1],"grid":[80,45,1],"threadsTotal":921600,"kernelLaunches":1,
                "gpuTime":0.81,"gpuTimeUnit":"ms","gpuName":"NVIDIA GeForce RTX 3060","serviceTaskId":"…"},
  "postId":null
}
```
Estados: `PENDING → PROCESSING → COMPLETED | FAILED | REJECTED`. Métricas `null` = no disponibles (fallo antes del lanzamiento).

### `GET /api/processing?limit=20&before=<ISO>` 🔒
Historial del usuario autenticado (mismo formato, más reciente primero).

### `GET /api/system/status` 🔒
`{queue:{policy, maxConcurrent, queueCapacity, queued, inFlight, completedSinceStart, failedSinceStart, rejectedSinceStart}, gpuService:{…/health}}`

## Publicaciones, likes y comentarios
| Método | Ruta | Descripción | Errores |
|---|---|---|---|
| GET | `/api/posts?limit&before&userId` 🔒 | feed cronológico (desc), paginado por cursor | |
| GET | `/api/posts/{id}` 🔒 | publicación | 404 |
| POST | `/api/posts` 🔒 | `{requestId, caption?}` → 201. Copia el resultado al bucket público | 403 ajeno · 409 `REQUEST_NOT_COMPLETED` / `ALREADY_PUBLISHED` |
| PATCH | `/api/posts/{id}` 🔒 | `{caption}` (solo propietario) | 403 |
| DELETE | `/api/posts/{id}` 🔒 | 204 (solo propietario; borra la imagen pública) | 403 |
| PUT / DELETE | `/api/posts/{id}/like` 🔒 | `{postId, likeCount, likedByMe}` (idempotente) | 404 |
| GET | `/api/posts/{id}/comments` 🔒 | lista cronológica | 404 |
| POST | `/api/posts/{id}/comments` 🔒 | `{content}` 1–500 → 201 | 400 `INVALID_COMMENT` |
| DELETE | `/api/comments/{id}` 🔒 | autor del comentario o dueño del post → 204 | 403 |

Objeto post: `{id, userId, username, avatarUrl, requestId, imageUrl (pública), caption, filter, likeCount, commentCount, likedByMe, createdAt, updatedAt}`.

## Tiempo real — `GET /api/events` 🔒 (`text/event-stream`)
Eventos SSE `{type, targetUserId, data, at}`:
`CONNECTED`, `POST_CREATED {postId,userId}`, `POST_UPDATED {postId,caption}`, `POST_DELETED {postId}`, `LIKE_UPDATED {postId,likeCount,userId,liked}`, `COMMENT_ADDED {postId,comment,commentCount}`, `COMMENT_DELETED {postId,commentId,commentCount}`, `PROCESSING_UPDATED {requestId,status}` (solo al propietario). Comentario `:ping` cada 15 s.

## Salud
`GET /api/health` (público) · `GET /actuator/health`.

## Red social: perfiles y seguidores
| Método | Ruta | Descripción |
|---|---|---|
| GET | `/api/users/{id}` 🔒 | perfil público: `{id, username, fullName, bio, postCount, followers, following, followedByMe, followsMe, isMe}` |
| PUT | `/api/users/{id}/follow` 🔒 | seguir (idempotente) → perfil actualizado · `400 SELF_FOLLOW` · `404` |
| DELETE | `/api/users/{id}/follow` 🔒 | dejar de seguir → perfil actualizado |
| GET | `/api/users/{id}/followers` 🔒 | lista `{id, username, fullName, followedByMe}` |
| GET | `/api/users/{id}/following` 🔒 | lista de cuentas seguidas |
| GET | `/api/users?q=texto` 🔒 | búsqueda por usuario o nombre (sin texto: sugerencias) |
| GET | `/api/posts?scope=following` 🔒 | feed solo con publicaciones propias y de cuentas seguidas |

Evento SSE adicional: `FOLLOW_UPDATED {userId, followerId, following, followers}`. Tabla `follows` (PK compuesta, CHECK contra seguirse a sí mismo, RLS): `supabase/migrations/004_follows.sql`.
