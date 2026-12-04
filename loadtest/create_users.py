#!/usr/bin/env python3
"""
Crea usuarios de prueba confirmados en Supabase Auth (Admin API, service_role key)
y escribe data/users.json para k6. Uso:
  SUPABASE_URL=https://xxx.supabase.co SUPABASE_SERVICE_ROLE_KEY=... python3 create_users.py 20
Si un usuario ya existe, se reutiliza (misma contraseña).
"""
import json, os, sys, urllib.request, urllib.error

N = int(sys.argv[1]) if len(sys.argv) > 1 else 20
URL = os.environ["SUPABASE_URL"].rstrip("/")
KEY = os.environ["SUPABASE_SERVICE_ROLE_KEY"]
PASSWORD = os.environ.get("TEST_PASSWORD", "UpsGlam#2026")

users = []
for i in range(1, N + 1):
    email = f"loadtest{i:03d}@upsglam.test"
    body = json.dumps({"email": email, "password": PASSWORD, "email_confirm": True,
                       "user_metadata": {"username": f"loadtest{i:03d}"}}).encode()
    req = urllib.request.Request(f"{URL}/auth/v1/admin/users", data=body, method="POST",
                                 headers={"apikey": KEY, "Content-Type": "application/json",
                                          **({"Authorization": f"Bearer {KEY}"} if KEY.startswith("eyJ") else {})})
    try:
        urllib.request.urlopen(req, timeout=20)
        print("creado", email)
    except urllib.error.HTTPError as e:
        msg = e.read().decode()
        print("ya existe / error", email, e.code, msg[:120])
    users.append({"email": email, "password": PASSWORD})

os.makedirs("data", exist_ok=True)
json.dump(users, open("data/users.json", "w"), indent=2)
print(f"data/users.json con {len(users)} usuarios")
