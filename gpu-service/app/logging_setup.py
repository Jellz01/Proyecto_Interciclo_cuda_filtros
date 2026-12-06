"""Registro estructurado (JSON por línea) en stdout y en archivo.

Cada evento lleva task_id y user_id cuando aplica, para correlacionar los
registros con las métricas guardadas por el backend y con las pruebas de carga.
"""
from __future__ import annotations

import json
import logging
import sys
import time
from logging.handlers import RotatingFileHandler

from .config import Config

_logger = logging.getLogger("gpu-service")


def setup(cfg: Config) -> None:
    if _logger.handlers:
        return
    _logger.setLevel(cfg.log_level.upper())
    fmt = logging.Formatter("%(message)s")
    sh = logging.StreamHandler(sys.stdout)
    sh.setFormatter(fmt)
    _logger.addHandler(sh)
    try:
        cfg.log_dir.mkdir(parents=True, exist_ok=True)
        fh = RotatingFileHandler(cfg.log_dir / "gpu-service.jsonl", maxBytes=20 * 2**20,
                                 backupCount=5, encoding="utf-8")
        fh.setFormatter(fmt)
        _logger.addHandler(fh)
    except OSError as exc:
        _logger.warning(json.dumps({"event": "log_file_unavailable", "error": str(exc)}))
    _logger.propagate = False


def log_event(event: str, level: int = logging.INFO, **fields) -> None:
    rec = {"ts": time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime()) + f".{int(time.time() * 1000) % 1000:03d}Z",
           "event": event, **fields}
    _logger.log(level, json.dumps(rec, ensure_ascii=False, default=str))
