# Servicio PyCUDA. Imagen "devel": PyCUDA compila los kernels con nvcc en tiempo
# de ejecución (SourceModule), por eso no basta la imagen "runtime".
# CUDA 12.8+ es necesario para GPUs Blackwell (RTX 50xx, sm_120).
ARG CUDA_IMAGE=nvidia/cuda:13.4.3-cudnn-devel-ubuntu24.04
FROM ${CUDA_IMAGE}

ARG APP_UID=1000
ENV DEBIAN_FRONTEND=noninteractive \
    PORT=5001 \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    CUDA_ROOT=/usr/local/cuda \
    PATH=/opt/venv/bin:/usr/local/cuda/bin:$PATH \
    DATA_DIR=/app/data \
    LOG_DIR=/app/logs

RUN apt-get update && apt-get install -y --no-install-recommends \
        python3 python3-venv python3-dev build-essential curl \
    && rm -rf /var/lib/apt/lists/* \
    && python3 -m venv /opt/venv

WORKDIR /app
COPY requirements.txt requirements-dev.txt ./
# libcuda.so real lo inyecta el NVIDIA Container Toolkit al ejecutar; para
# compilar PyCUDA se enlaza contra el stub del toolkit.
RUN pip install --no-cache-dir --upgrade pip \
    && LIBRARY_PATH=/usr/local/cuda/lib64/stubs pip install --no-cache-dir -r requirements-dev.txt

COPY app ./app
COPY assets ./assets
COPY tests ./tests
COPY scripts ./scripts
COPY wsgi.py run.py gunicorn.conf.py ./

# Usuario sin privilegios (UID 1000 = usuario típico del host, para que el
# volumen ./gpu-service/logs sea escribible).
RUN (userdel -r ubuntu 2>/dev/null || true) \
    && useradd -m -u ${APP_UID} appuser \
    && mkdir -p /app/data /app/logs /app/evidence \
    && chown -R appuser /app
USER appuser

EXPOSE 5001 8000
HEALTHCHECK --interval=15s --timeout=5s --start-period=60s --retries=5 \
    CMD curl -fsS "http://localhost:${PORT}/health" || exit 1
CMD ["gunicorn", "-c", "gunicorn.conf.py", "wsgi:app"]
