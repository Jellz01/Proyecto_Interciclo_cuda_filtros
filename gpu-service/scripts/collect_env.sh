#!/usr/bin/env bash
# Recolecta el entorno (GPU, CPU, RAM, SO, driver, CUDA, Python, PyCUDA, Java,
# Docker) para la sección "Entorno" del informe. Salida: evidence/entorno.txt
set -u
OUT="$(dirname "$0")/../evidence/entorno.txt"
mkdir -p "$(dirname "$OUT")"
{
  echo "# Entorno - $(date -Iseconds)"
  echo "## SO";            uname -a; cat /etc/os-release 2>/dev/null | head -4
  echo "## CPU";           lscpu 2>/dev/null | grep -E 'Model name|^CPU\(s\)|Thread|MHz' | head -6
  echo "## RAM";           free -h
  echo "## GPU / driver";  nvidia-smi --query-gpu=name,driver_version,memory.total,compute_cap --format=csv 2>&1; nvidia-smi 2>&1 | head -5
  echo "## CUDA toolkit";  nvcc --version 2>&1 | tail -2
  echo "## Python";        python3 --version 2>&1
  echo "## PyCUDA";        python3 -c "import pycuda, pycuda.driver as d; d.init(); print('pycuda', pycuda.VERSION_TEXT, '| CUDA', d.get_version(), '| driver', d.get_driver_version())" 2>&1
  echo "## Java";          java -version 2>&1 | head -1
  echo "## Docker";        docker --version 2>&1; docker compose version 2>&1
  echo "## NVIDIA Container Toolkit"; nvidia-ctk --version 2>&1 | head -1
  echo "## GPU dentro de contenedor"; docker compose exec -T gpu-service nvidia-smi --query-gpu=name,driver_version --format=csv 2>&1 | head -3
} | tee "$OUT"
echo "Guardado en $OUT"
