#!/usr/bin/env bash
# =====================================================================
# UPSGlam · Datos de demostración (usuarios, publicaciones, seguidores, likes y comentarios)
#
# Usa el FLUJO REAL de la app (no inserta filas a mano en la base de datos):
#   registro (Supabase Auth) -> procesamiento en el servicio GPU -> publicación
#   -> seguir / likes / comentarios por la API.
# Así cada publicación tiene su solicitud, su resultado en Storage y sus métricas
# reales del servicio GPU (nada inventado).
#
# Fotos: picsum.photos (fotografías libres, Unsplash License), descargadas con curl.
#
# Uso (recomendado con el servidor GPU real):
#   BASE_URL=http://IP_DEL_SERVIDOR:8080 ./scripts/seed_demo.sh
# Opcional: SEED_POSTS_PER_USER=2  DEMO_PASSWORD='Demo2026!'
# =====================================================================
cd "$(dirname "$0")/.."
BASE="${BASE_URL:-http://localhost:8080}"
PW="${DEMO_PASSWORD:-Demo2026!}"
PER_USER="${SEED_POSTS_PER_USER:-2}"
IMG_DIR="scripts/seed_images"
mkdir -p "$IMG_DIR"

USERS=(maria.ups carlos.foto ana.lens diego.viajes sofia.arte luis.ingenia)
NAMES=("María Torres" "Carlos Peña" "Ana Vélez" "Diego Ríos" "Sofía Andrade" "Luis Paredes")
FILTERS=(ups_brand sobel emboss sharpen mean laplacian ups_brand sharpen sobel emboss ups_brand mean)
PARAMS=('{"intensity":0.85}' '{"scale":1.5}' '{"strength":1.2}' '{"strength":1.5}' '{"kernel_size":7}' '{"neighbors":8}'
        '{"intensity":0.6,"logo_position":"top_right"}' '{"strength":0.8}' '{"scale":2.0}' '{"strength":2.0}' '{"intensity":1.0,"logo_position":"center"}' '{"kernel_size":11}')
CAPTIONS=("Orgullo salesiano 💙💛" "Bordes que cuentan historias" "Relieve de una tarde tranquila" "Más nítido imposible"
          "Un poco de calma en la ciudad" "Solo contornos" "Campus vibes" "Detalles que no se ven a simple vista"
          "Sobel en modo artista" "Texturas" "Identidad UPS en GPU ✨" "Desenfoque suave para cerrar el día")
COMMENTS=("¡Qué buen filtro! 🔥" "Me encanta el efecto UPS" "¿Qué kernel usaste?" "Brutal la nitidez"
          "Se ve increíble en GPU" "Top 👏" "Quiero probar ese filtro" "Ese relieve quedó genial")

json() { python3 -c "import sys,json
try:
  d=json.load(sys.stdin)
  for k in '$1'.split('.'):
    d=d[int(k)] if isinstance(d,list) else d.get(k)
  print('' if d is None else d)
except Exception: print('')"; }

api() { # metodo ruta token [args curl...]
  local m=$1 p=$2 t=$3; shift 3
  if [ -n "$t" ]; then curl -s -X "$m" -H "Authorization: Bearer $t" "$@" "$BASE$p"
  else curl -s -X "$m" "$@" "$BASE$p"; fi
}

login() { api POST /api/auth/login "" -H "Content-Type: application/json" -d "{\"email\":\"$1\",\"password\":\"$2\"}"; }

echo "== UPSGlam · datos de demostración · $BASE"
curl -sf "$BASE/api/health" >/dev/null || { echo "El backend no responde en $BASE"; exit 1; }

# ---------- 1) usuarios ----------
TOKENS=(); IDS=()
for i in "${!USERS[@]}"; do
  u=${USERS[$i]}; email="$u@upsglam.test"
  api POST /api/auth/register "" -H "Content-Type: application/json" \
    -d "{\"email\":\"$email\",\"password\":\"$PW\",\"username\":\"${u//./_}\",\"fullName\":\"${NAMES[$i]}\"}" >/dev/null
  r=$(login "$email" "$PW"); TOKENS[$i]=$(echo "$r" | json accessToken); IDS[$i]=$(echo "$r" | json userId)
  if [ -z "${TOKENS[$i]}" ]; then echo "  ✗ $email: $r"; else echo "  ✓ usuario ${u//./_}"; fi
  sleep 0.3
done

# ---------- 2) publicaciones (procesadas de verdad) ----------
n=0
for i in "${!USERS[@]}"; do
  t=${TOKENS[$i]}; [ -z "$t" ] && continue
  for k in $(seq 1 "$PER_USER"); do
    img="$IMG_DIR/${USERS[$i]}_$k.jpg"
    [ -s "$img" ] || curl -sL "https://picsum.photos/seed/upsglam-${USERS[$i]}-$k/1080/1080" -o "$img"
    f=${FILTERS[$((n % ${#FILTERS[@]}))]}; prm=${PARAMS[$((n % ${#PARAMS[@]}))]}; cap=${CAPTIONS[$((n % ${#CAPTIONS[@]}))]}
    rid=$(api POST /api/processing "$t" -H "Idempotency-Key: seed-${USERS[$i]}-$k" -F "file=@$img" -F "filter=$f" -F "params=$prm" | json requestId)
    st=""
    for w in $(seq 1 120); do
      st=$(api GET "/api/processing/$rid" "$t" | json status)
      case "$st" in COMPLETED|FAILED|REJECTED) break;; esac; sleep 1
    done
    if [ "$st" = "COMPLETED" ]; then
      code=$(api POST /api/posts "$t" -o /dev/null -w "%{http_code}" -H "Content-Type: application/json" \
        -d "{\"requestId\":\"$rid\",\"caption\":\"$cap\"}")
      echo "  ✓ ${USERS[$i]} publicó ($f) → HTTP $code"
    else
      echo "  ✗ ${USERS[$i]} $f → $st (solicitud $rid)"
    fi
    n=$((n+1))
  done
done

# ---------- 3) seguidores ----------
N=${#USERS[@]}
for i in "${!USERS[@]}"; do
  t=${TOKENS[$i]}; [ -z "$t" ] && continue
  for d in 1 2 3; do j=$(( (i + d) % N )); api PUT "/api/users/${IDS[$j]}/follow" "$t" >/dev/null; done
done
# las cuentas del equipo (si existen) siguen y son seguidas por los usuarios demo
for acc in joseph fabian; do
  r=$(login "$acc@upsglam.test" "${TEAM_PASSWORD:-UpsGlam2026}"); tt=$(echo "$r" | json accessToken); id=$(echo "$r" | json userId)
  [ -z "$tt" ] && continue
  for i in 0 2 4; do [ -n "${IDS[$i]}" ] && api PUT "/api/users/${IDS[$i]}/follow" "$tt" >/dev/null; done
  for i in "${!USERS[@]}"; do [ -n "${TOKENS[$i]}" ] && api PUT "/api/users/$id/follow" "${TOKENS[$i]}" >/dev/null; done
  echo "  ✓ $acc conectado con los usuarios demo"
done
echo "  ✓ seguidores creados"

# ---------- 4) likes y comentarios ----------
POSTS=$(api GET "/api/posts?limit=50" "${TOKENS[0]}" | python3 -c "import sys,json; print(' '.join(p['id']+':'+p['userId'] for p in json.load(sys.stdin)))")
c=0
for i in "${!USERS[@]}"; do
  t=${TOKENS[$i]}; [ -z "$t" ] && continue
  for pu in $POSTS; do
    pid=${pu%%:*}; owner=${pu##*:}
    [ "$owner" = "${IDS[$i]}" ] && continue
    if [ $(( (c + i) % 3 )) -ne 0 ]; then api PUT "/api/posts/$pid/like" "$t" >/dev/null; fi
    if [ $(( (c + i) % 4 )) -eq 0 ]; then
      txt=${COMMENTS[$((c % ${#COMMENTS[@]}))]}
      api POST "/api/posts/$pid/comments" "$t" -H "Content-Type: application/json" -d "{\"content\":\"$txt\"}" >/dev/null
    fi
    c=$((c+1))
  done
done
echo "  ✓ likes y comentarios"
echo "== Listo. Usuarios demo: ${USERS[*]} (@upsglam.test, contraseña: $PW)"
