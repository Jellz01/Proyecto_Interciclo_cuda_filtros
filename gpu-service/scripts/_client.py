"""Cliente HTTP mínimo para los scripts de prueba del servicio GPU."""
from __future__ import annotations

import os
import time

import requests

BASE = os.getenv("GPU_SERVICE_URL", "http://localhost:5001")
TOKEN = os.getenv("INTERNAL_TOKEN", "")


def headers(user: str | None = None) -> dict:
    h = {}
    if user:
        h["X-User-Id"] = user
    if TOKEN:
        h["X-Internal-Token"] = TOKEN
    return h


def submit(data: bytes, user: str, filt: str, params: str = "{}", name: str = "img.jpg",
           wait: bool = False, corr: str | None = None, timeout: float = 120):
    h = headers(user)
    if corr:
        h["X-Correlation-Id"] = corr
    return requests.post(f"{BASE}/api/v1/process" + ("?wait=true" if wait else ""), headers=h,
                         data={"filter": filt, "params": params},
                         files={"image": (name, data)}, timeout=timeout)


def poll(task_id: str, user: str, timeout: float = 120, interval: float = 0.05) -> dict:
    t0 = time.time()
    while time.time() - t0 < timeout:
        r = requests.get(f"{BASE}/api/v1/tasks/{task_id}", headers=headers(user), timeout=30)
        r.raise_for_status()
        body = r.json()
        if body["status"] in ("completed", "failed", "rejected"):
            return body
        time.sleep(interval)
    raise TimeoutError(task_id)


def result(task_id: str, user: str) -> requests.Response:
    return requests.get(f"{BASE}/api/v1/tasks/{task_id}/result", headers=headers(user), timeout=60)
