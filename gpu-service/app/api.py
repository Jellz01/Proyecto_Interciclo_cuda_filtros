"""API REST del servicio de procesamiento GPU (Flask).

Endpoints (detalle en docs/API_GPU.md):
  GET  /health                         estado del servicio y diagnóstico de GPU
  GET  /api/v1/filters                 catálogo de filtros y parámetros
  POST /api/v1/process[?wait=true]     encola una imagen (multipart) -> task_id
  GET  /api/v1/tasks/<id>              estado + métricas GPU de la tarea
  GET  /api/v1/tasks/<id>/result       imagen PNG resultante
  GET  /api/v1/stats                   contadores, cola y tiempos recientes
  POST /process                        contrato síncrono del backend WebFlux (app/contract.py)
"""
from __future__ import annotations

import hmac
import json
import re

from flask import Flask, jsonify, request, send_file
from werkzeug.exceptions import HTTPException, RequestEntityTooLarge

from . import contract
from . import filters as flt
from .config import Config
from .errors import ServiceError
from .logging_setup import log_event, setup as setup_logging
from .task_manager import COMPLETED, FAILED, REJECTED, TaskManager
from .validation import check_upload

USER_ID_RE = re.compile(r"^[A-Za-z0-9_.:@\-]{1,128}$")
FAILED_HTTP = {"GPU_UNAVAILABLE": 503, "GPU_OUT_OF_MEMORY": 503, "INVALID_IMAGE": 400,
               "IMAGE_TOO_LARGE": 413, "IMAGE_TOO_SMALL": 400}


def create_app(cfg: Config | None = None, engine_factory=None, start_worker: bool = True) -> Flask:
    cfg = cfg or Config()
    setup_logging(cfg)
    if engine_factory is None:
        from .gpu_engine import GpuEngine
        engine_factory = GpuEngine

    app = Flask(__name__)
    app.config["MAX_CONTENT_LENGTH"] = int((cfg.max_upload_mb + 1) * 1024 * 1024)
    app.json.sort_keys = False
    tm = TaskManager(cfg, engine_factory)
    app.extensions["task_manager"] = tm
    if start_worker:
        tm.start()

    # ------------------------------------------------------------ helpers
    def err(exc: ServiceError, **extra):
        body = {"error": exc.to_dict(), **extra}
        return jsonify(body), exc.http_status

    def require_internal_token():
        if cfg.internal_token:
            got = request.headers.get("X-Internal-Token", "")
            if not hmac.compare_digest(got, cfg.internal_token):
                raise ServiceError("UNAUTHORIZED", "Token interno inválido o ausente.", 401)

    def require_user() -> str:
        uid = (request.headers.get("X-User-Id") or request.form.get("user_id") or "").strip()
        if not uid:
            raise ServiceError("MISSING_USER", "Falta el identificador de usuario (header X-User-Id).", 400)
        if not USER_ID_RE.match(uid):
            raise ServiceError("INVALID_USER", "Identificador de usuario con formato inválido.", 400)
        return uid

    def owned_task(task_id: str):
        uid = require_user()
        task = tm.get(task_id)
        # Mismo 404 para "no existe" y "es de otro usuario": no se revela existencia.
        if task is None or task.user_id != uid:
            raise ServiceError("TASK_NOT_FOUND", "Tarea no encontrada para este usuario.", 404)
        return task

    @app.errorhandler(ServiceError)
    def _service_error(exc: ServiceError):
        log_event("request_error", path=request.path, code=exc.code, message=exc.message)
        return err(exc)

    @app.errorhandler(RequestEntityTooLarge)
    def _too_large(_exc):
        return err(ServiceError("FILE_TOO_LARGE", f"La solicitud supera {cfg.max_upload_mb} MB.", 413))

    @app.errorhandler(HTTPException)
    def _http(exc: HTTPException):
        return err(ServiceError("HTTP_" + str(exc.code), exc.description or exc.name, exc.code or 500))

    @app.errorhandler(Exception)
    def _unexpected(exc: Exception):
        log_event("unhandled_exception", path=request.path, error=repr(exc))
        return err(ServiceError("INTERNAL_ERROR", "Error interno del servicio.", 500))

    @app.after_request
    def _headers(resp):
        tid = getattr(request, "_task_id", None)
        if tid:
            resp.headers["X-Task-Id"] = tid
        return resp

    # ---------------------------------------------------------- endpoints
    @app.get("/health")
    def health():
        tm.ready.wait(timeout=0.5)
        body = {"service": "upsglam-gpu-service", "queue": {"size": tm.q.qsize(), "max": cfg.queue_max}}
        if tm.engine is not None:
            body.update(status="ok", gpu=tm.gpu_info)
            return jsonify(body), 200
        if not tm.ready.is_set():
            body.update(status="starting", detail="Inicializando GPU y compilando kernels.")
            return jsonify(body), 503
        body.update(status="gpu_unavailable", error=tm.gpu_error)
        return jsonify(body), 503

    @app.get("/api/v1/filters")
    def list_filters():
        require_internal_token()
        return jsonify({"filters": flt.catalog()})

    @app.post("/api/v1/process")
    def process():
        require_internal_token()
        uid = require_user()
        spec = flt.get_filter(request.form.get("filter"))
        raw_params = request.form.get("params") or "{}"
        try:
            params_in = json.loads(raw_params)
        except json.JSONDecodeError as exc:
            raise ServiceError("INVALID_PARAMS", "'params' no es JSON válido.", 400) from exc
        params = flt.validate_params(spec, params_in)

        f = request.files.get("image")
        if f is None:
            raise ServiceError("EMPTY_FILE", "No se recibió ninguna imagen (campo 'image').", 400)
        data = f.read()
        info = check_upload(data, cfg)
        info["bytes"] = len(data)

        if tm.ready.is_set() and tm.engine is None:
            raise ServiceError("GPU_UNAVAILABLE", "GPU no disponible; no se aceptan tareas.", 503,
                               {"diagnostic": tm.gpu_error})

        corr = (request.headers.get("X-Correlation-Id") or request.form.get("correlation_id") or "")[:128] or None
        task = tm.submit(uid, corr, spec, params, info, data)
        request._task_id = task.id

        if task.status == REJECTED:
            resp = jsonify({"error": task.error, "task": task.public()})
            resp.headers["Retry-After"] = "2"
            return resp, 429

        if request.args.get("wait", "").lower() in ("1", "true", "yes"):
            task.done.wait(timeout=cfg.sync_wait_timeout_s)
            if task.status == COMPLETED:
                return jsonify(task.public()), 200
            if task.status == FAILED:
                code = FAILED_HTTP.get((task.error or {}).get("code"), 500)
                return jsonify({"error": task.error, "task": task.public()}), code

        resp = jsonify(task.public())
        resp.headers["Location"] = f"/api/v1/tasks/{task.id}"
        return resp, 202

    @app.get("/api/v1/tasks/<task_id>")
    def task_status(task_id: str):
        require_internal_token()
        task = owned_task(task_id)
        request._task_id = task.id
        return jsonify(task.public())

    @app.get("/api/v1/tasks/<task_id>/result")
    def task_result(task_id: str):
        require_internal_token()
        task = owned_task(task_id)
        request._task_id = task.id
        if task.status == COMPLETED and task.result_path:
            return send_file(task.result_path, mimetype="image/png", max_age=0,
                             download_name=f"{task.id}.png")
        if task.status in (FAILED, REJECTED):
            return jsonify({"error": task.error, "task": task.public()}), 422
        return jsonify({"error": {"code": "NOT_READY", "message": f"Estado actual: {task.status}"},
                        "task": task.public()}), 409

    @app.get("/api/v1/stats")
    def stats():
        require_internal_token()
        return jsonify({**tm.stats(), "gpu": tm.gpu_info, "gpu_error": tm.gpu_error})

    # POST /process: contrato síncrono del backend WebFlux (ver app/contract.py)
    contract.register(app, tm, cfg)
    return app
