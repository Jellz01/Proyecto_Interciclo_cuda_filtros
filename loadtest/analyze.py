#!/usr/bin/env python3
"""
Análisis de resultados k6 de UPSGlam (por etapa).

  python3 analyze.py results/raw_load.csv results/raw_stress.csv results/raw_recovery.csv \
          [--gpu results/gpu_metrics_export.csv] [--out results/report]

Genera:
  - <out>_stages.csv / .md : por etapa -> solicitudes, completadas, fallidas, rechazadas, timeouts,
    % error, mediana y p95 del PROCESAMIENTO COMPLETO, procesamientos exitosos/s, ventana medida.
  - <out>_http.csv         : métricas HTTP por tipo de llamada (submit / poll / download) — separadas
    de los procesamientos (una consulta NO es una imagen procesada).
  - <out>_gpu_join.csv     : correlación por request_id con las métricas GPU exportadas de Supabase.
  - gráficas PNG.
La etapa "warmup" se reporta aparte y no se mezcla con las mediciones.
"""
import argparse
import sys
from urllib.parse import parse_qs

import pandas as pd

try:
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
except Exception:  # pragma: no cover
    plt = None

ap = argparse.ArgumentParser()
ap.add_argument("csv", nargs="+")
ap.add_argument("--gpu", help="CSV exportado con sql/export_gpu_metrics.sql")
ap.add_argument("--out", default="results/report")
a = ap.parse_args()

frames = []
for f in a.csv:
    d = pd.read_csv(f, low_memory=False)
    d["source"] = f
    frames.append(d)
df = pd.concat(frames, ignore_index=True)

def tag(s, k):
    if not isinstance(s, str) or not s:
        return None
    v = parse_qs(s).get(k)
    return v[0] if v else None

df["stage"] = df["extra_tags"].map(lambda s: tag(s, "stage"))
df["stage"] = df["stage"].fillna(df["scenario"])
df["request_id"] = df["extra_tags"].map(lambda s: tag(s, "request_id"))
df = df[df["stage"].notna() & (df["stage"] != "")]

order = list(dict.fromkeys(df.sort_values("timestamp")["stage"]))

def count(sub, metric):
    return int(sub.loc[sub.metric_name == metric, "metric_value"].sum())

rows = []
for st in order:
    s = df[df.stage == st]
    t0, t1 = s.timestamp.min(), s.timestamp.max()
    window = max(1, t1 - t0 + 1)
    comp = s.loc[s.metric_name == "processing_complete_ms", "metric_value"]
    ok = count(s, "processing_ok")
    failed = count(s, "processing_failed")
    rejected = count(s, "processing_rejected")
    timeouts = count(s, "processing_timeout")
    httperr = count(s, "processing_http_error")
    total = ok + failed + rejected + timeouts + httperr
    gk = s.loc[s.metric_name == "gpu_kernel_ms", "metric_value"]
    qw = s.loc[s.metric_name == "server_queue_wait_ms", "metric_value"]
    gs = s.loc[s.metric_name == "gpu_service_ms", "metric_value"]
    rows.append({
        "etapa": st,
        "ventana_s": int(window),
        "solicitudes": total,
        "completadas": ok,
        "fallidas": failed,
        "rechazadas": rejected,
        "timeouts": timeouts,
        "errores_http": httperr,
        "pct_no_exitosas": round(100 * (total - ok) / total, 2) if total else None,
        "mediana_completo_ms": round(comp.median(), 1) if len(comp) else None,
        "p95_completo_ms": round(comp.quantile(0.95), 1) if len(comp) else None,
        "exitosos_por_s": round(ok / window, 3),
        "mediana_espera_cola_ms": round(qw.median(), 1) if len(qw) else None,
        "mediana_servicio_gpu_ms": round(gs.median(), 1) if len(gs) else None,
        "mediana_kernel_gpu_ms": round(gk.median(), 3) if len(gk) else None,
        "errores_correspondencia": count(s, "correspondence_errors"),
        "resultado_distinto_al_validado": count(s, "result_hash_mismatch"),
    })

stages = pd.DataFrame(rows)
stages.to_csv(f"{a.out}_stages.csv", index=False)
with open(f"{a.out}_stages.md", "w") as fh:
    fh.write(stages.to_markdown(index=False) if hasattr(stages, "to_markdown") else stages.to_string(index=False))
print("\n=== Procesamiento completo por etapa (solo procesamientos, no peticiones HTTP) ===")
print(stages.to_string(index=False))

# ---------------- métricas HTTP separadas ----------------
h = df[df.metric_name == "http_req_duration"].copy()
if len(h):
    http = h.groupby(["stage", "name"]).agg(
        peticiones=("metric_value", "size"),
        mediana_ms=("metric_value", "median"),
        p95_ms=("metric_value", lambda x: x.quantile(0.95)),
    ).reset_index()
    fails = df[df.metric_name == "http_req_failed"].groupby(["stage", "name"])["metric_value"].mean().rename("tasa_fallo_http")
    http = http.merge(fails, on=["stage", "name"], how="left").round(2)
    http.to_csv(f"{a.out}_http.csv", index=False)
    print("\n=== Métricas HTTP (por tipo de llamada) ===")
    print(http.to_string(index=False))

# ---------------- correlación con métricas GPU persistidas ----------------
if a.gpu:
    g = pd.read_csv(a.gpu)
    comp = df[df.metric_name == "processing_complete_ms"][["stage", "request_id", "metric_value"]].rename(
        columns={"metric_value": "cliente_completo_ms"})
    j = comp.merge(g, on="request_id", how="left")
    j.to_csv(f"{a.out}_gpu_join.csv", index=False)
    missing = j["gpu_time"].isna().sum() if "gpu_time" in j else len(j)
    print(f"\n=== Correlación con Supabase: {len(j)} procesamientos, {missing} sin métrica GPU ===")
    if "gpu_time" in j:
        j["pct_gpu"] = 100 * j["gpu_time"] / j["cliente_completo_ms"]
        print(j.groupby("stage")[["cliente_completo_ms", "queue_wait_ms", "gpu_service_ms", "gpu_time", "pct_gpu"]].median().round(2).to_string())

# ---------------- gráficas ----------------
if plt is not None and len(stages):
    meas = stages[stages.etapa != "warmup"]
    fig, ax = plt.subplots(1, 3, figsize=(15, 4))
    ax[0].plot(meas.etapa, meas.mediana_completo_ms, marker="o", label="mediana")
    ax[0].plot(meas.etapa, meas.p95_completo_ms, marker="s", label="p95")
    ax[0].set_title("Tiempo de procesamiento completo (ms)"); ax[0].legend(); ax[0].tick_params(axis="x", rotation=30)
    ax[1].bar(meas.etapa, meas.exitosos_por_s, color="#003C71")
    ax[1].set_title("Procesamientos exitosos por segundo"); ax[1].tick_params(axis="x", rotation=30)
    ax[2].bar(meas.etapa, meas.pct_no_exitosas.fillna(0), color="#F2A900")
    ax[2].set_title("% no exitosas (fallos + rechazos + timeouts)"); ax[2].tick_params(axis="x", rotation=30)
    ax[2].set_ylim(0, max(5, float(meas.pct_no_exitosas.fillna(0).max()) * 1.2))
    fig.tight_layout(); fig.savefig(f"{a.out}_etapas.png", dpi=130)

    c = df[df.metric_name == "processing_complete_ms"]
    if len(c):
        fig, ax = plt.subplots(figsize=(12, 4))
        for st in order:
            x = c[c.stage == st]
            ax.scatter(x.timestamp - df.timestamp.min(), x.metric_value, s=6, label=st)
        ax.set_xlabel("segundos desde el inicio"); ax.set_ylabel("ms"); ax.set_title("Procesamiento completo en el tiempo")
        ax.legend(markerscale=3, fontsize=8); fig.tight_layout(); fig.savefig(f"{a.out}_timeline.png", dpi=130)
    print(f"\nGráficas: {a.out}_etapas.png, {a.out}_timeline.png")
