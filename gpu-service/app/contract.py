"""Adaptador al contrato del backend WebFlux (docs/GPU_SERVICE_CONTRACT.md).

  POST /process   multipart: file, filter, params (JSON), request_id, user_id
                  -> respuesta SÍNCRONA con el PNG en base64 y las métricas GPU.

Traduce los códigos de filtro del catálogo de Supabase (mean, sharpen,
laplacian, sobel, emboss, ups_brand) a los filtros propios del servicio y usa
la MISMA cola FIFO y el MISMO worker GPU que /api/v1/process: no hay una
segunda ruta de ejecución. El request_id del backend se guarda como
correlation_id de la tarea, así aparece en cada línea de log del servicio.
"""
from __future__ import annotations

import base64
import json
import logging
import re
from pathlib import Path

from flask import Flask, jsonify, request
from werkzeug.exceptions import RequestEntityTooLarge

from . import filters as flt
from .config import Config
from .errors import ServiceError
from .logging_setup import log_event
from .task_manager import COMPLETED, REJECTED, TaskManager
from .validation import check_upload

ID_RE = re.compile(r"^[A-Za-z0-9_.:@\-]{1,128}$")


def _laplacian(p: dict) -> dict:
    # Bordes de color sobre la foto (modo "color"); por defecto 8 vecinos (supabase/migrations/003).
    return {"mode": "color", "variant": str(p.get("neighbors", 8)).split(".")[0]}


def _rename(mapping: dict[str, str], defaults: dict | None = None):
    """Renombra parámetros y aplica los valores por defecto del catálogo de Supabase."""
    def conv(p: dict) -> dict:
        return {mapping.get(k, k): v for k, v in {**(defaults or {}), **p}.items()}
    return conv


# código del contrato -> (filtro propio, conversión de parámetros)
CONTRACT_FILTERS = {
    "mean": ("media", _rename({})),
    "sharpen": ("nitidez", _rename({"strength": "amount"})),
    "laplacian": ("laplaciano", _laplacian),
    "sobel": ("sobel", _rename({})),
    "emboss": ("relieve", _rename({})),
    "neon": ("neon", _rename({})),
    "oleo": ("oleo", _rename({})),
    "ups_brand": ("ups", _rename({}, {"intensity": 0.8, "logo_opacity": 0.6,
                                      "logo_position": "bottom_right"})),
}



def resolve_filter(code: str):
    """Código de Supabase -> (filtro propio, conversión). Si el código no tiene
    mapeo explícito pero coincide con un filtro propio (p. ej. 'oleo',
    'aberracion'), se usa tal cual: basta con insertar la fila en la tabla
    `filters` con ese code y los mismos nombres de parámetros de filters.py."""
    if code in CONTRACT_FILTERS:
        return CONTRACT_FILTERS[code]
    if code in flt.FILTERS:
        return code, _rename({})
    raise ServiceError("UNKNOWN_FILTER", f"Filtro desconocido: '{code}'.", 400,
                       {"available": sorted(set(CONTRACT_FILTERS) | set(flt.FILTERS))})


# código interno -> (HTTP, error_code del contrato)
ERROR_MAP = {
    "MISSING_FILTER": (400, "UNKNOWN_FILTER"),
    "UNKNOWN_FILTER": (400, "UNKNOWN_FILTER"),
    "INVALID_PARAMS": (400, "INVALID_PARAMS"),
    "EMPTY_FILE": (400, "EMPTY_FILE"),
    "MISSING_REQUEST_ID": (400, "INVALID_PARAMS"),
    "FILE_TOO_LARGE": (413, "FILE_TOO_LARGE"),
    "UNSUPPORTED_FORMAT": (415, "INVALID_IMAGE_FORMAT"),
    "INVALID_IMAGE": (422, "CORRUPT_IMAGE"),
    "IMAGE_TOO_LARGE": (422, "IMAGE_DIMENSIONS_EXCEEDED"),
    "IMAGE_TOO_SMALL": (422, "IMAGE_DIMENSIONS_EXCEEDED"),
    "QUEUE_FULL": (503, "QUEUE_FULL"),
    "GPU_UNAVAILABLE": (503, "GPU_UNAVAILABLE"),
    "GPU_TIMEOUT": (504, "GPU_TIMEOUT"),
}


def _metrics_fields(m: dict | None) -> dict:
    m = m or {}
    launches = m.get("kernel_launches") or []
    return {
        "width": m.get("width"),
        "height": m.get("height"),
        "block": m.get("block_dim"),
        "grid": m.get("grid_dim"),
        "threads_total": m.get("threads_launched"),
        "kernel_launches": len(launches) if launches else None,
        "gpu_time_ms": m.get("gpu_time_ms"),
        "h2d_ms": m.get("h2d_ms"),
        "d2h_ms": m.get("d2h_ms"),
    }


def register(app: Flask, tm: TaskManager, cfg: Config) -> None:

    def failure(request_id: str | None, code: str, message: str, task=None, details=None):
        http, contract_code = ERROR_MAP.get(code, (500, "CUDA_ERROR"))
        body = {"request_id": request_id, "task_id": task.id if task else None,
                "status": "REJECTED" if http == 503 else "FAILED",
                "error_code": contract_code, "message": message,
                **_metrics_fields(task.metrics if task else None)}
        if contract_code != code:
            body["service_error_code"] = code
        if details:
            body["details"] = details
        log_event("contract_failed", logging.WARNING, request_id=request_id,
                  task_id=body["task_id"], http=http, error_code=contract_code, service_code=code)
        return jsonify(body), http

    @app.post("/process")
    def contract_process():
        request_id = None
        try:
            form = request.form
            request_id = (form.get("request_id") or request.headers.get("X-Request-Id") or "").strip()
            if not ID_RE.match(request_id):
                raise ServiceError("MISSING_REQUEST_ID", "Falta 'request_id' o tiene formato inválido.", 400)
            user_id = (form.get("user_id") or request.headers.get("X-User-Id") or "").strip()
            if not ID_RE.match(user_id):
                user_id = "anonymous"

            code = (form.get("filter") or "").strip().lower()
            internal_id, convert = resolve_filter(code)
            try:
                raw = json.loads(form.get("params") or "{}")
            except json.JSONDecodeError as exc:
                raise ServiceError("INVALID_PARAMS", "'params' no es JSON válido.", 400) from exc
            if not isinstance(raw, dict):
                raise ServiceError("INVALID_PARAMS", "'params' debe ser un objeto JSON.", 400)
            spec = flt.get_filter(internal_id)
            params = flt.validate_params(spec, convert(raw))

            f = request.files.get("file") or request.files.get("image")
            if f is None:
                raise ServiceError("EMPTY_FILE", "No se recibió ninguna imagen (campo 'file').", 400)
            data = f.read()
            info = check_upload(data, cfg)
            info["bytes"] = len(data)
        except RequestEntityTooLarge:
            return failure(request_id, "FILE_TOO_LARGE", f"La solicitud supera {cfg.max_upload_mb} MB.")
        except ServiceError as exc:
            return failure(request_id, exc.code, exc.message, details=exc.details or None)

        if tm.ready.is_set() and tm.engine is None:
            return failure(request_id, "GPU_UNAVAILABLE", "GPU no disponible; no se aceptan tareas.",
                           details=tm.gpu_error)

        task = tm.submit(user_id, request_id, spec, params, info, data)
        request._task_id = task.id
        if task.status == REJECTED:
            return failure(request_id, "QUEUE_FULL", task.error["message"], task)

        if not task.done.wait(timeout=cfg.sync_wait_timeout_s):
            return failure(request_id, "GPU_TIMEOUT",
                           f"La tarea no terminó en {cfg.sync_wait_timeout_s:.0f} s (sigue en cola).", task)
        if task.status != COMPLETED:
            err = task.error or {}
            return failure(request_id, err.get("code", "INTERNAL_ERROR"), err.get("message", "Fallo."), task)

        png = Path(task.result_path).read_bytes()
        body = {"request_id": request_id, "task_id": task.id, "status": "COMPLETED",
                "filter": code, "service_filter": spec.id, "params": task.params,
                **_metrics_fields(task.metrics),
                "gpu_name": (task.metrics or {}).get("device") or (tm.gpu_info or {}).get("name"),
                "result_png_base64": base64.b64encode(png).decode("ascii")}
        return jsonify(body), 200
