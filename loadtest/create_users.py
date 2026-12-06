#!/usr/bin/env python3
"""
Crea usuarios de prueba para k6 y escribe data/users.json.

Modo recomendado (sin claves ni SSL): registra por la API del backend, el mismo camino que la app.
  BASE_URL=http://localhost:8080 python3 create_users.py 20
  (requiere "Confirm email" desactivado en Supabase Auth)

Modo alternativo (Admin API de Supabase, usuarios confirmados):
  SUPABASE_URL=... SUPABASE_SERVICE_ROLE_KEY=... python3 create_users.py 20

Si un usuario ya existe, se reutiliza (misma contraseña).
"""
import json
import os
import sys
import time
import urllib.error
import urllib.request

N = int(sys.argv[1]) if len(sys.argv) > 1 else 20
PASSWORD = os.environ.get("TEST_PASSWORD", "UpsGlam#2026")
BASE_URL = os.environ.get("BASE_URL", "").rstrip("/")


def post(url, body, headers):
    req = urllib.request.Request(url, data=json.dumps(body).encode(), method="POST",
                                 headers={"Content-Type": "application/json", **headers})
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return r.status, r.read().decode()
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()


users = []
for i in range(1, N + 1):
    email = f"loadtest{i:03d}@upsglam.test"
    name = f"loadtest{i:03d}"
    if BASE_URL:
        code, body = post(f"{BASE_URL}/api/auth/register",
                          {"email": email, "password": PASSWORD, "username": name, "fullName": f"Usuario carga {i}"}, {})
        if code == 200:
            print("creado", email)
        else:
            # ¿ya existe? se comprueba iniciando sesión
            lc, lb = post(f"{BASE_URL}/api/auth/login", {"email": email, "password": PASSWORD}, {})
            print(("ya existe (login OK)" if lc == 200 else f"ERROR registro {code} / login {lc}"), email,
                  "" if lc == 200 else body[:160])
        time.sleep(0.4)  # evita el límite de registros de Supabase Auth
    else:
        url = os.environ["SUPABASE_URL"].rstrip("/")
        key = os.environ["SUPABASE_SERVICE_ROLE_KEY"]
        headers = {"apikey": key, **({"Authorization": f"Bearer {key}"} if key.startswith("eyJ") else {})}
        code, body = post(f"{url}/auth/v1/admin/users",
                          {"email": email, "password": PASSWORD, "email_confirm": True, "user_metadata": {"username": name}},
                          headers)
        print("creado" if code in (200, 201) else f"ya existe / error {code}", email)
    users.append({"email": email, "password": PASSWORD})

os.makedirs("data", exist_ok=True)
with open("data/users.json", "w") as f:
    json.dump(users, f, indent=2)
print(f"data/users.json con {len(users)} usuarios")
