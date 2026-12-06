"""Validación funcional contra el servicio EN EJECUCIÓN (con GPU real).

Genera evidencias en evidence/funcional/:
  * resultado de cada filtro (7) sobre una imagen representativa,
  * casos de entradas inválidas con su mensaje,
  * prueba de recuperación (fallo -> solicitud válida atendida),
  * resultados.json / resultados.csv con entrada, esperado, obtenido.

Uso:  python scripts/smoke_test.py [ruta_imagen]
      (GPU_SERVICE_URL=http://localhost:5001 por defecto)
"""
from __future__ import annotations

import csv
import io
import json
import sys
from pathlib import Path

import numpy as np
import requests
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parent))
import _client as c  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "evidence" / "funcional"
OUT.mkdir(parents=True, exist_ok=True)
rows = []


def record(prueba, entrada, esperado, obtenido, ok, task_id=None, extra=None):
    rows.append({"prueba": prueba, "entrada": entrada, "esperado": esperado, "obtenido": obtenido,
                 "ok": ok, "task_id": task_id, **(extra or {})})
    print(("OK   " if ok else "FAIL ") + f"{prueba}: {obtenido}")


def main():
    img_path = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "sample_images" / "escena_hd_1280x720.jpg"
    data = img_path.read_bytes()
    user = "smoke-user"

    h = requests.get(f"{c.BASE}/health", timeout=30)
    record("health", "GET /health", "200 + GPU", f"{h.status_code} {h.json().get('gpu', {}).get('name')}",
           h.status_code == 200)
    (OUT / "health.json").write_text(json.dumps(h.json(), indent=2, ensure_ascii=False))

    cases = [("media", {"kernel_size": 9}), ("nitidez", {"amount": 1.5}),
             ("laplaciano", {"variant": "8", "mode": "abs"}), ("neon", {}),
             ("oleo", {"radius": 5}), ("aberracion", {}), ("ups", {})]
    for fid, params in cases:
        r = c.submit(data, user, fid, json.dumps(params), img_path.name, wait=True)
        body = r.json()
        task = body.get("task", body)
        ok = r.status_code == 200 and task["status"] == "completed"
        if ok:
            png = c.result(task["task_id"], user)
            (OUT / f"{fid}.png").write_bytes(png.content)
            ok = png.status_code == 200
        m = task.get("metrics") or {}
        record(f"filtro_{fid}", f"{img_path.name} {params}", "completed + PNG",
               f"{task['status']} gpu={m.get('gpu_time_ms')}ms block={m.get('block_dim')} "
               f"grid={m.get('grid_dim')} hilos={m.get('threads_launched')}", ok, task["task_id"],
               {"gpu_time_ms": m.get("gpu_time_ms"), "threads": m.get("threads_launched")})
        (OUT / f"{fid}_task.json").write_text(json.dumps(task, indent=2, ensure_ascii=False))

    # ---- Entradas inválidas
    noise = np.random.default_rng(0).integers(0, 256, (2200, 2200, 3), dtype=np.uint8)
    buf = io.BytesIO(); Image.fromarray(noise).save(buf, "PNG")
    big_dims = io.BytesIO(); Image.new("RGB", (5000, 5000)).save(big_dims, "PNG")
    invalid = [
        ("archivo_no_valido", b"texto plano, no imagen" * 30, "media", "{}", "INVALID_IMAGE"),
        ("archivo_muy_pesado", buf.getvalue(), "media", "{}", "FILE_TOO_LARGE"),
        ("dimensiones_excedidas", big_dims.getvalue(), "media", "{}", "IMAGE_TOO_LARGE"),
        ("filtro_desconocido", data, "acuarela", "{}", "UNKNOWN_FILTER"),
        ("parametro_no_permitido", data, "media", '{"kernel_size": 4}', "INVALID_PARAMS"),
        ("parametro_fuera_de_rango", data, "oleo", '{"radius": 50}', "INVALID_PARAMS"),
    ]
    for name, payload, fid, params, expected in invalid:
        r = c.submit(payload, user, fid, params, "x.jpg", wait=True)
        got = r.json().get("error", {})
        record(name, f"{fid} {params} ({len(payload)} B)", expected,
               f"HTTP {r.status_code} {got.get('code')}: {got.get('message')}", got.get("code") == expected)

    # ---- Continuidad / recuperación: tras los errores, una solicitud válida
    r = c.submit(data, user, "media", "{}", img_path.name, wait=True)
    record("recuperacion_tras_errores", "media tras 6 errores", "completed",
           r.json().get("status"), r.status_code == 200, r.json().get("task_id"))

    (OUT / "resultados.json").write_text(json.dumps(rows, indent=2, ensure_ascii=False))
    with open(OUT / "resultados.csv", "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=sorted({k for r in rows for k in r}))
        w.writeheader(); w.writerows(rows)
    fails = [r for r in rows if not r["ok"]]
    print(f"\n{len(rows) - len(fails)}/{len(rows)} OK. Evidencias en {OUT}")
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
