#!/usr/bin/env bash
# Ejecuta el plan completo: smoke -> carga (2 repeticiones) -> estrés -> recuperación -> análisis.
# Uso: BASE_URL=http://192.168.1.50:8080 ./run_all.sh
set -u
cd "$(dirname "$0")"
: "${BASE_URL:?Defina BASE_URL, ej. http://192.168.1.50:8080}"
mkdir -p results
TS=$(date +%Y%m%d_%H%M%S)
COMMON="-e BASE_URL=$BASE_URL -e FILTER=${FILTER:-mean} -e PARAMS=${PARAMS:-{\"kernel_size\":9\}} -e REF_SHA256=${REF_SHA256:-}"

echo "== 0) Smoke (valida flujo y muestra SHA256 de referencia)"
k6 run -e MODE=smoke $COMMON --out csv=results/raw_smoke_$TS.csv upsglam_load.js | tee results/log_smoke_$TS.txt

echo "== 1) Carga: 3 niveles crecientes (repetición 1)"
k6 run -e MODE=load $COMMON --out csv=results/raw_load1_$TS.csv upsglam_load.js | tee results/log_load1_$TS.txt
sleep 60
echo "== 2) Carga: repetición 2 (consistencia)"
k6 run -e MODE=load $COMMON --out csv=results/raw_load2_$TS.csv upsglam_load.js | tee results/log_load2_$TS.txt
sleep 60
echo "== 3) Estrés: incremento progresivo hasta degradación o límite documentado"
k6 run -e MODE=stress $COMMON --out csv=results/raw_stress_$TS.csv upsglam_load.js | tee results/log_stress_$TS.txt
echo "== 4) Recuperación: carga baja después del estrés (sin pausa larga)"
sleep 20
k6 run -e MODE=recovery $COMMON --out csv=results/raw_recovery_$TS.csv upsglam_load.js | tee results/log_recovery_$TS.txt

echo "== 5) Análisis"
python3 analyze.py results/raw_load1_$TS.csv --out results/report_load1_$TS
python3 analyze.py results/raw_load2_$TS.csv --out results/report_load2_$TS
python3 analyze.py results/raw_stress_$TS.csv results/raw_recovery_$TS.csv --out results/report_stress_recovery_$TS
echo "Listo. Exporte sql/export_gpu_metrics.sql a results/gpu_metrics_export.csv y ejecute:"
echo "  python3 analyze.py results/raw_*_$TS.csv --gpu results/gpu_metrics_export.csv --out results/report_all_$TS"
