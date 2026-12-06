"""Envío opcional de métricas al backend (push) cuando una tarea termina.

El backend también recibe las métricas en la respuesta/consulta de la tarea
(pull). Este push es complementario: si BACKEND_CALLBACK_URL está vacío no se
usa, y un fallo aquí nunca cambia el estado de la tarea.
"""
from __future__ import annotations

import json
import logging
import urllib.request
from concurrent.futures import ThreadPoolExecutor

from .config import Config
from .logging_setup import log_event

_pool = ThreadPoolExecutor(max_workers=2, thread_name_prefix="callback")


def notify(cfg: Config, payload: dict) -> None:
    if not cfg.backend_callback_url:
        return
    _pool.submit(_send, cfg, payload)


def _send(cfg: Config, payload: dict) -> None:
    body = json.dumps(payload, default=str).encode()
    headers = {"Content-Type": "application/json"}
    if cfg.internal_token:
        headers["X-Internal-Token"] = cfg.internal_token
    for attempt in (1, 2, 3):
        try:
            req = urllib.request.Request(cfg.backend_callback_url, data=body, headers=headers, method="POST")
            with urllib.request.urlopen(req, timeout=5) as resp:  # noqa: S310 - URL de configuración
                log_event("callback_sent", task_id=payload.get("task_id"), status=resp.status, attempt=attempt)
                return
        except Exception as exc:  # noqa: BLE001
            log_event("callback_failed", logging.WARNING, task_id=payload.get("task_id"),
                      attempt=attempt, error=str(exc)[:200])
