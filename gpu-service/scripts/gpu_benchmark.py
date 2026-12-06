"""Comportamiento de los kernels frente al tamaño de imagen y al tamaño de bloque.

Ejecuta el motor GPU directamente (sin HTTP) y mide con eventos CUDA:
tiempo de kernels, H2D y D2H, para cada filtro, resolución y bloque.
Incluye calentamiento descartado y N repeticiones (mediana y p95).

Uso:  python scripts/gpu_benchmark.py --reps 20 --blocks 8x8 16x16 32x8 32x32
Salida: evidence/benchmark/<timestamp>.csv
"""
from __future__ import annotations

import argparse
import csv
import statistics
import sys
import time
from dataclasses import replace
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "scripts"))
from app.config import Config  # noqa: E402
from app.filters import FILTERS, validate_params  # noqa: E402
from app.gpu_engine import GpuEngine  # noqa: E402
from make_test_images import SIZES, scene  # noqa: E402


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--reps", type=int, default=20)
    ap.add_argument("--warmup", type=int, default=3)
    ap.add_argument("--blocks", nargs="+", default=["16x16"])
    ap.add_argument("--filters", nargs="+", default=list(FILTERS))
    ap.add_argument("--sizes", nargs="+", default=list(SIZES))
    args = ap.parse_args()

    imgs = {s: np.ascontiguousarray(np.asarray(scene(*SIZES[s]), dtype=np.uint8)) for s in args.sizes}
    out = ROOT / "evidence" / "benchmark"
    out.mkdir(parents=True, exist_ok=True)
    path = out / f"benchmark_{time.strftime('%Y%m%d-%H%M%S')}.csv"
    rows = []
    for blk in args.blocks:
        bx, by = map(int, blk.lower().split("x"))
        eng = GpuEngine(replace(Config(), block_x=bx, block_y=by))
        dev = eng.info()["name"]
        try:
            for fid in args.filters:
                spec = FILTERS[fid]
                params = validate_params(spec, {})
                for s, img in imgs.items():
                    for _ in range(args.warmup):
                        eng.run(spec, img, params)
                    k, h2d, d2h = [], [], []
                    for _ in range(args.reps):
                        _, _, m = eng.run(spec, img, params)
                        k.append(m["gpu_time_ms"]); h2d.append(m["h2d_ms"]); d2h.append(m["d2h_ms"])
                    ks = sorted(k)
                    row = {"device": dev, "block": blk, "filter": fid, "size": s,
                           "width": img.shape[1], "height": img.shape[0], "reps": args.reps,
                           "grid": "x".join(map(str, m["grid_dim"])), "threads_launched": m["threads_launched"],
                           "kernel_ms_median": round(statistics.median(k), 4),
                           "kernel_ms_p95": round(ks[int(0.95 * (len(ks) - 1))], 4),
                           "h2d_ms_median": round(statistics.median(h2d), 4),
                           "d2h_ms_median": round(statistics.median(d2h), 4),
                           "mpix_per_s": round(img.shape[0] * img.shape[1] / 1e6 / (statistics.median(k) / 1000), 1)}
                    rows.append(row)
                    print(row, flush=True)
        finally:
            eng.close()
    with open(path, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0]))
        w.writeheader(); w.writerows(rows)
    print("CSV:", path)


if __name__ == "__main__":
    main()
