"""Prueba de procesamiento concurrente y aislamiento DIRECTO al servicio GPU.

Alcance medido: servicio PyCUDA aislado (sin WebFlux ni Supabase). Sirve para
caracterizar la GPU, la cola y el rechazo controlado, y para separar el tiempo
de cómputo GPU del resto en el análisis del informe. El plan de carga oficial
(k6/JMeter a través del backend con usuarios autenticados) es complementario.

Flujo por tarea: POST imagen -> consultas de estado -> GET resultado PNG.
El tiempo de respuesta de una tarea va desde el envío hasta tener la imagen
final descargada (no se cuenta como completada una tarea solo aceptada).

Etapas: calentamiento -> niveles de carga (usuarios simultáneos) -> pausa ->
recuperación (nivel bajo). Cada usuario virtual usa SU propia imagen; cada
resultado se compara byte a byte contra el resultado validado de esa imagen
obtenido antes de la carga (correspondencia usuario-solicitud-resultado).

Uso:
  python scripts/concurrency_test.py --levels 1 4 8 16 --duration 30 --filter media
Salida: evidence/concurrencia/<timestamp>/{tareas.csv, resumen.json}
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import io
import json
import statistics
import sys
import threading
import time
from pathlib import Path

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parent))
import _client as c  # noqa: E402
from make_test_images import scene  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]


def user_image(i: int, w: int, h: int) -> bytes:
    buf = io.BytesIO()
    scene(w, h, seed=1000 + i).save(buf, "JPEG", quality=90)
    return buf.getvalue()


def pixels_hash(png: bytes) -> str:
    return hashlib.sha256(np.asarray(Image.open(io.BytesIO(png))).tobytes()).hexdigest()


def one_task(stage: str, user: str, data: bytes, args, expected: str | None) -> dict:
    t0 = time.perf_counter()
    rec = {"stage": stage, "user": user, "task_id": None, "http_submit": None, "status": None,
           "error_code": None, "correct": None, "t_start": time.time()}
    try:
        r = c.submit(data, user, args.filter, args.params, f"{user}.jpg", corr=f"{stage}-{user}")
        rec["http_submit"] = r.status_code
        body = r.json()
        if r.status_code == 429:
            rec.update(status="rejected", error_code="QUEUE_FULL", task_id=body["task"]["task_id"])
        elif r.status_code != 202:
            rec.update(status="error", error_code=body.get("error", {}).get("code"))
        else:
            rec["task_id"] = body["task_id"]
            task = c.poll(body["task_id"], user)
            rec["status"] = task["status"]
            m = task.get("metrics") or {}
            rec.update(gpu_time_ms=m.get("gpu_time_ms"), h2d_ms=m.get("h2d_ms"), d2h_ms=m.get("d2h_ms"),
                       threads=m.get("threads_launched"),
                       queue_wait_ms=task["timings_ms"]["queue_wait"],
                       service_processing_ms=task["timings_ms"]["processing"],
                       owner_ok=task["user_id"] == user)
            if task["status"] == "completed":
                png = c.result(task["task_id"], user)
                if png.status_code == 200:
                    h = pixels_hash(png.content)
                    rec["correct"] = (expected is None or h == expected) and rec["owner_ok"]
                    rec["result_hash"] = h
                else:
                    rec.update(status="error", error_code=f"RESULT_HTTP_{png.status_code}")
            else:
                rec["error_code"] = (task.get("error") or {}).get("code")
    except Exception as exc:  # noqa: BLE001
        rec.update(status="error", error_code=type(exc).__name__)
    rec["total_ms"] = round((time.perf_counter() - t0) * 1000, 2)
    return rec


def run_stage(stage: str, users: int, duration: float, images: list[bytes], expected: list[str],
              args, out: list) -> None:
    stop = time.time() + duration

    def vu(i: int):
        while time.time() < stop:
            rec = one_task(stage, f"vu{i:03d}", images[i], args, expected[i])
            out.append(rec)
            if rec["status"] == "rejected":
                time.sleep(args.backoff)  # respeta el rechazo (Retry-After) antes de reintentar
            elif args.think > 0:
                time.sleep(args.think)

    th = [threading.Thread(target=vu, args=(i,)) for i in range(users)]
    print(f"[{stage}] {users} usuarios x {duration}s ...", flush=True)
    [t.start() for t in th]
    [t.join() for t in th]


def pct(vals, p):
    if not vals:
        return None
    vals = sorted(vals)
    k = (len(vals) - 1) * p
    f = int(k)
    return round(vals[f] + (vals[min(f + 1, len(vals) - 1)] - vals[f]) * (k - f), 2)


def summarize(stage: str, recs: list[dict]) -> dict:
    ok = [r for r in recs if r["status"] == "completed" and r["correct"]]
    if not recs:
        return {"stage": stage, "n": 0}
    window = max(r["t_start"] + r["total_ms"] / 1000 for r in recs) - min(r["t_start"] for r in recs)
    tt = [r["total_ms"] for r in ok]
    gpu = [r["gpu_time_ms"] for r in ok if r.get("gpu_time_ms") is not None]
    qw = [r["queue_wait_ms"] for r in ok if r.get("queue_wait_ms") is not None]
    return {
        "stage": stage, "solicitudes": len(recs), "ventana_s": round(window, 2),
        "exitosas_correctas": len(ok),
        "rechazadas_429": sum(r["status"] == "rejected" for r in recs),
        "fallidas": sum(r["status"] in ("failed", "error") for r in recs),
        "resultado_incorrecto": sum(r["status"] == "completed" and not r["correct"] for r in recs),
        "pct_error_o_rechazo": round(100 * (len(recs) - len(ok)) / len(recs), 2),
        "procesamientos_exitosos_por_s": round(len(ok) / window, 3) if window else None,
        "tiempo_total_ms": {"mediana": pct(tt, .5), "p95": pct(tt, .95), "max": max(tt) if tt else None},
        "espera_en_cola_ms": {"mediana": pct(qw, .5), "p95": pct(qw, .95)},
        "gpu_kernels_ms": {"mediana": pct(gpu, .5), "p95": pct(gpu, .95)},
        "nota": "Estadísticas de tiempo solo sobre tareas exitosas y correctas.",
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--levels", type=int, nargs="+", default=[1, 4, 8, 16])
    ap.add_argument("--duration", type=float, default=30)
    ap.add_argument("--warmup", type=float, default=10)
    ap.add_argument("--rest", type=float, default=15)
    ap.add_argument("--recovery-users", type=int, default=2)
    ap.add_argument("--filter", default="media")
    ap.add_argument("--params", default='{"kernel_size": 9}')
    ap.add_argument("--width", type=int, default=1280)
    ap.add_argument("--height", type=int, default=720)
    ap.add_argument("--backoff", type=float, default=1.0, help="espera tras un 429 (s)")
    ap.add_argument("--think", type=float, default=0.0, help="pausa entre tareas de un usuario (s)")
    args = ap.parse_args()

    n = max(args.levels + [args.recovery_users])
    images = [user_image(i, args.width, args.height) for i in range(n)]
    print("Obteniendo resultados de referencia (secuencial)...", flush=True)
    expected = []
    for i, data in enumerate(images):
        rec = one_task("referencia", f"vu{i:03d}", data, args, None)
        if rec["status"] != "completed":
            sys.exit(f"No se pudo obtener la referencia del usuario {i}: {rec}")
        expected.append(rec["result_hash"])

    recs: list[dict] = []
    run_stage("calentamiento", min(2, n), args.warmup, images, expected, args, recs)
    for lv in args.levels:
        run_stage(f"carga_{lv}u", lv, args.duration, images, expected, args, recs)
    print(f"Pausa {args.rest}s", flush=True)
    time.sleep(args.rest)
    run_stage("recuperacion", args.recovery_users, args.duration, images, expected, args, recs)

    out = ROOT / "evidence" / "concurrencia" / time.strftime("%Y%m%d-%H%M%S")
    out.mkdir(parents=True, exist_ok=True)
    keys = sorted({k for r in recs for k in r})
    with open(out / "tareas.csv", "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=keys)
        w.writeheader(); w.writerows(recs)
    stages = list(dict.fromkeys(r["stage"] for r in recs))
    summary = {"config": vars(args), "alcance": "servicio GPU directo (sin WebFlux/Supabase)",
               "etapas": [summarize(s, [r for r in recs if r["stage"] == s]) for s in stages]}
    (out / "resumen.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False))
    for s in summary["etapas"]:
        print(json.dumps(s, ensure_ascii=False))
    print("Resultados en", out)


if __name__ == "__main__":
    main()
