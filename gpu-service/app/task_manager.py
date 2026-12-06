"""Gestión de solicitudes: registro con identificador, estados, cola y worker GPU.

Política de concurrencia (documentada en docs/CONCURRENCIA_Y_ERRORES.md):
  * El servidor HTTP atiende muchas conexiones a la vez (hilos de gunicorn).
  * Toda solicitud válida se encola en una cola FIFO acotada (QUEUE_MAX).
  * UN solo hilo worker es dueño del contexto CUDA y ejecuta los kernels de una
    solicitud a la vez (no hay kernels de distintas solicitudes en paralelo).
  * Cola llena -> rechazo controlado (HTTP 429 + Retry-After), sin perder las
    tareas ya aceptadas.
"""
from __future__ import annotations

import logging
import queue
import shutil
import threading
import time
import uuid
from dataclasses import dataclass, field
from datetime import datetime, timezone
from typing import Callable

from PIL import Image

from . import callback
from .config import Config
from .errors import GpuProcessingError, ServiceError
from .filters import FilterSpec
from .logging_setup import log_event
from .validation import decode_rgb

QUEUED, PROCESSING, COMPLETED, FAILED, REJECTED = "queued", "processing", "completed", "failed", "rejected"
TERMINAL = {COMPLETED, FAILED, REJECTED}


def _iso(ts: float | None) -> str | None:
    return datetime.fromtimestamp(ts, tz=timezone.utc).isoformat(timespec="milliseconds") if ts else None


def _ms(a: float | None, b: float | None) -> float | None:
    return round((b - a) * 1000, 3) if a and b else None


@dataclass
class Task:
    id: str
    user_id: str
    correlation_id: str | None
    spec: FilterSpec
    params: dict
    input_info: dict
    data: bytes | None
    created_at: float = field(default_factory=time.time)
    status: str = QUEUED
    started_at: float | None = None
    finished_at: float | None = None
    queue_position: int | None = None
    metrics: dict | None = None
    error: dict | None = None
    result_path: str | None = None
    encode_ms: float | None = None
    done: threading.Event = field(default_factory=threading.Event, repr=False)

    def base_metrics(self) -> dict:
        """Métricas 'no disponibles' (null) para fallos previos al lanzamiento."""
        return {"filter": self.spec.id, "width": self.input_info.get("width"),
                "height": self.input_info.get("height"), "block_dim": None, "grid_dim": None,
                "threads_launched": None, "kernel_launches": [], "gpu_time_ms": None,
                "h2d_ms": None, "d2h_ms": None, "timing_method": "cuda_events",
                "metrics_available": False}

    def public(self) -> dict:
        return {
            "task_id": self.id,
            "correlation_id": self.correlation_id,
            "user_id": self.user_id,
            "status": self.status,
            "filter": self.spec.id,
            "params": self.params,
            "input": {k: v for k, v in self.input_info.items()},
            "created_at": _iso(self.created_at),
            "started_at": _iso(self.started_at),
            "finished_at": _iso(self.finished_at),
            "queue_position_at_submit": self.queue_position,
            "timings_ms": {
                "queue_wait": _ms(self.created_at, self.started_at),
                "processing": _ms(self.started_at, self.finished_at),
                "total": _ms(self.created_at, self.finished_at),
                "png_encode": self.encode_ms,
            },
            "metrics": self.metrics,
            "error": self.error,
            "result_url": f"/api/v1/tasks/{self.id}/result" if self.status == COMPLETED else None,
        }


class TaskManager:
    def __init__(self, cfg: Config, engine_factory: Callable[..., object]):
        self.cfg = cfg
        self.engine_factory = engine_factory
        self.q: queue.Queue[Task | None] = queue.Queue(maxsize=cfg.queue_max)
        self.tasks: dict[str, Task] = {}
        self.lock = threading.Lock()
        self.engine = None
        self.gpu_info: dict | None = None
        self.gpu_error: dict | None = None
        self._last_init_try = 0.0
        self.ready = threading.Event()
        self.started_at = time.time()
        self.counters = {QUEUED: 0, COMPLETED: 0, FAILED: 0, REJECTED: 0}
        self._stop = threading.Event()
        self.results_dir = cfg.data_dir / "results"
        self.results_dir.mkdir(parents=True, exist_ok=True)
        self.current_task: str | None = None

    # -------------------------------------------------------------- ciclo
    def start(self) -> None:
        threading.Thread(target=self._worker, name="gpu-worker", daemon=True).start()
        threading.Thread(target=self._janitor, name="janitor", daemon=True).start()

    def stop(self) -> None:
        self._stop.set()
        self.q.put(None)

    def _init_engine(self) -> None:
        self._last_init_try = time.time()
        try:
            self.engine = self.engine_factory(self.cfg, log=log_event)
            self.gpu_info = self.engine.info()
            self.gpu_error = None
            log_event("gpu_ready", **self.gpu_info)
        except ServiceError as exc:
            self.engine = None
            self.gpu_error = exc.to_dict()
            log_event("gpu_unavailable", logging.ERROR, **self.gpu_error)
        except Exception as exc:  # noqa: BLE001 - p.ej. error de compilación nvcc
            self.engine = None
            self.gpu_error = {"code": "GPU_INIT_ERROR", "message": f"Fallo al inicializar la GPU: {exc}"}
            log_event("gpu_unavailable", logging.ERROR, **self.gpu_error)

    def _worker(self) -> None:
        self._init_engine()
        self.ready.set()
        while not self._stop.is_set():
            try:
                task = self.q.get(timeout=10)
            except queue.Empty:
                # Sin trabajo: si la GPU no estaba disponible, reintentar inicializarla.
                if self.engine is None:
                    self._init_engine()
                continue
            if task is None:
                break
            self._process(task)
        if self.engine is not None:
            self.engine.close()

    # ----------------------------------------------------------- envío
    def submit(self, user_id: str, correlation_id: str | None, spec: FilterSpec,
               params: dict, input_info: dict, data: bytes) -> Task:
        task = Task(id=str(uuid.uuid4()), user_id=user_id, correlation_id=correlation_id,
                    spec=spec, params=params, input_info=input_info, data=data)
        with self.lock:
            self.tasks[task.id] = task
            task.queue_position = self.q.qsize() + (1 if self.current_task else 0)
            try:
                self.q.put_nowait(task)
                self.counters[QUEUED] += 1
            except queue.Full:
                task.status = REJECTED
                task.finished_at = time.time()
                task.data = None
                task.metrics = task.base_metrics()
                task.error = {"code": "QUEUE_FULL",
                              "message": f"Capacidad alcanzada ({self.cfg.queue_max} en cola). Reintente."}
                self.counters[REJECTED] += 1
                task.done.set()
        log_event("task_rejected" if task.status == REJECTED else "task_queued",
                  logging.WARNING if task.status == REJECTED else logging.INFO,
                  task_id=task.id, user_id=user_id, correlation_id=correlation_id, filter=spec.id,
                  params=params, width=input_info.get("width"), height=input_info.get("height"),
                  queue_size=self.q.qsize())
        if task.status == REJECTED:
            callback.notify(self.cfg, task.public())
        return task

    def get(self, task_id: str) -> Task | None:
        return self.tasks.get(task_id)

    # ------------------------------------------------------- procesamiento
    def _process(self, task: Task) -> None:
        task.status = PROCESSING
        task.started_at = time.time()
        self.current_task = task.id
        log_event("task_started", task_id=task.id, user_id=task.user_id, filter=task.spec.id,
                  queue_wait_ms=_ms(task.created_at, task.started_at))
        try:
            if self.engine is None and time.time() - self._last_init_try > 5:
                self._init_engine()  # la GPU pudo volver a estar disponible
            if self.engine is None:
                raise ServiceError("GPU_UNAVAILABLE",
                                   (self.gpu_error or {}).get("message", "GPU no disponible."), 503)

            img = decode_rgb(task.data, self.cfg)
            out, _, metrics = self.engine.run(task.spec, img, task.params, task_id=task.id)
            metrics["metrics_available"] = True

            t0 = time.perf_counter()
            tdir = self.results_dir / task.id
            tdir.mkdir(parents=True, exist_ok=True)
            path = tdir / "result.png"
            Image.fromarray(out).save(path, "PNG", compress_level=3)
            task.encode_ms = round((time.perf_counter() - t0) * 1000, 3)

            task.metrics = metrics
            task.result_path = str(path)
            task.status = COMPLETED
            self.counters[COMPLETED] += 1
        except GpuProcessingError as exc:
            partial = exc.details.pop("partial_metrics", None)
            self._fail(task, exc)
            if exc.launched and partial:
                partial["metrics_available"] = False  # hubo lanzamiento pero sin tiempo válido
                task.metrics = partial
            if exc.fatal and self.engine is not None:
                log_event("gpu_context_reset", logging.WARNING, task_id=task.id, reason=exc.code)
                self.engine.close()
                self.engine = None
                self._init_engine()
        except ServiceError as exc:
            self._fail(task, exc)
        except Exception as exc:  # noqa: BLE001
            self._fail(task, ServiceError("INTERNAL_ERROR", f"Error interno: {exc}", 500))
        finally:
            task.finished_at = time.time()
            task.data = None  # libera la imagen original de memoria
            self.current_task = None
            task.done.set()
            m = task.metrics or {}
            log_event("task_completed" if task.status == COMPLETED else "task_failed",
                      logging.INFO if task.status == COMPLETED else logging.ERROR,
                      task_id=task.id, user_id=task.user_id, correlation_id=task.correlation_id,
                      filter=task.spec.id, status=task.status, width=m.get("width"), height=m.get("height"),
                      block_dim=m.get("block_dim"), grid_dim=m.get("grid_dim"),
                      threads_launched=m.get("threads_launched"), gpu_time_ms=m.get("gpu_time_ms"),
                      h2d_ms=m.get("h2d_ms"), d2h_ms=m.get("d2h_ms"),
                      processing_ms=_ms(task.started_at, task.finished_at),
                      total_ms=_ms(task.created_at, task.finished_at), error=task.error)
            callback.notify(self.cfg, task.public())

    def _fail(self, task: Task, exc: ServiceError) -> None:
        task.status = FAILED
        task.error = exc.to_dict()
        task.metrics = task.base_metrics()
        self.counters[FAILED] += 1

    # ---------------------------------------------------------- limpieza
    def _janitor(self) -> None:
        while not self._stop.wait(30):
            self.cleanup()

    def cleanup(self, now: float | None = None) -> int:
        now = now or time.time()
        removed = []
        with self.lock:
            finished = sorted((t for t in self.tasks.values() if t.status in TERMINAL and t.finished_at),
                              key=lambda t: t.finished_at)
            over = max(0, len(self.tasks) - self.cfg.max_tasks_in_memory)
            for i, t in enumerate(finished):
                if now - t.finished_at > self.cfg.result_ttl_s or i < over:
                    removed.append(self.tasks.pop(t.id))
        for t in removed:
            shutil.rmtree(self.results_dir / t.id, ignore_errors=True)
        if removed:
            log_event("tasks_expired", count=len(removed))
        return len(removed)

    def stats(self) -> dict:
        with self.lock:
            done = [t for t in self.tasks.values() if t.status == COMPLETED and t.metrics]
        gpu = sorted(t.metrics["gpu_time_ms"] for t in done if t.metrics.get("gpu_time_ms") is not None)
        return {
            "uptime_s": round(time.time() - self.started_at, 1),
            "queue_size": self.q.qsize(),
            "queue_max": self.cfg.queue_max,
            "processing": self.current_task,
            "counters": dict(self.counters),
            "tasks_in_memory": len(self.tasks),
            "gpu_time_ms_recent": {
                "n": len(gpu),
                "median": gpu[len(gpu) // 2] if gpu else None,
                "max": gpu[-1] if gpu else None,
            },
        }
