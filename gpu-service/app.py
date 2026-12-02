"""
UPSGlam · Servicio REST de procesamiento GPU (FastAPI + PyCUDA).
Contrato con el backend: docs/GPU_SERVICE_CONTRACT.md

POLÍTICA DE SOLICITUDES SIMULTÁNEAS:
  - FastAPI atiende muchas conexiones concurrentes (asyncio), pero TODOS los kernels se ejecutan
    en UN hilo trabajador dueño del contexto CUDA (los kernels se ejecutan en serie, uno por
    solicitud, sobre un único contexto). Esto evita condiciones de carrera en el contexto y en la
    memoria constante de la máscara.
  - Cola FIFO acotada (GPU_MAX_QUEUE). Si está llena -> HTTP 503 QUEUE_FULL (rechazo controlado).
  - Sin GPU / sin CUDA -> /health y /process responden 503 GPU_UNAVAILABLE con el diagnóstico.
    NUNCA se sustituye silenciosamente PyCUDA por CPU.
"""
import asyncio
import base64
import io
import json
import logging
import os
import queue
import threading
import time
import uuid
from concurrent.futures import Future

import numpy as np
from fastapi import FastAPI, File, Form, UploadFile
from fastapi.responses import JSONResponse
from PIL import Image, ImageDraw, ImageFont

from kernels import BLOCK, CUDA_SRC, grid_for, mask_for

MAX_QUEUE = int(os.getenv("GPU_MAX_QUEUE", "16"))
MAX_BYTES = int(os.getenv("MAX_IMAGE_BYTES", str(10 * 1024 * 1024)))
MAX_W = int(os.getenv("MAX_IMAGE_WIDTH", "4096"))
MAX_H = int(os.getenv("MAX_IMAGE_HEIGHT", "4096"))
LOGO_PATH = os.getenv("UPS_LOGO_PATH", "assets/logo_ups.png")

os.makedirs("logs", exist_ok=True)
log = logging.getLogger("gpu")
log.setLevel(logging.INFO)
for h in (logging.StreamHandler(), logging.FileHandler("logs/gpu_requests.log")):
    h.setFormatter(logging.Formatter("%(asctime)s %(levelname)s %(message)s"))
    log.addHandler(h)

# Esquema de parámetros (igual a la tabla public.filters de Supabase)
SCHEMA = {
    "mean": {"kernel_size": ("int", 3, 21, 5, True)},
    "sharpen": {"strength": ("float", 0.1, 5.0, 1.0, False)},
    "laplacian": {"neighbors": ("enum", [4, 8], None, 8, False)},
    "sobel": {"scale": ("float", 0.25, 4.0, 1.0, False)},
    "emboss": {"strength": ("float", 0.5, 3.0, 1.0, False)},
    "ups_brand": {
        "intensity": ("float", 0.0, 1.0, 0.8, False),
        "logo_opacity": ("float", 0.0, 1.0, 0.6, False),
        "logo_position": ("enum", ["bottom_right", "bottom_left", "top_right", "top_left", "center"], None, "bottom_right", False),
    },
}


class InputError(Exception):
    def __init__(self, status, code, message):
        super().__init__(message)
        self.status, self.code, self.message = status, code, message


def validate_params(filter_code, raw):
    if filter_code not in SCHEMA:
        raise InputError(400, "UNKNOWN_FILTER", f"Filtro desconocido: '{filter_code}'")
    try:
        given = json.loads(raw or "{}")
    except Exception:
        raise InputError(400, "INVALID_PARAMS", "params no es JSON válido")
    if not isinstance(given, dict):
        raise InputError(400, "INVALID_PARAMS", "params debe ser un objeto JSON")
    extra = set(given) - set(SCHEMA[filter_code])
    if extra:
        raise InputError(400, "INVALID_PARAMS", f"Parámetros no permitidos: {sorted(extra)}")
    out = {}
    for name, (typ, a, b, default, odd) in SCHEMA[filter_code].items():
        v = given.get(name, default)
        if typ == "enum":
            if v not in a:
                raise InputError(400, "INVALID_PARAMS", f"{name} debe ser uno de {a}")
        else:
            if isinstance(v, bool) or not isinstance(v, (int, float)):
                raise InputError(400, "INVALID_PARAMS", f"{name} debe ser numérico")
            if typ == "int" and float(v) != int(v):
                raise InputError(400, "INVALID_PARAMS", f"{name} debe ser entero")
            if not (a <= v <= b):
                raise InputError(400, "INVALID_PARAMS", f"{name} fuera de rango [{a}, {b}]")
            if odd and int(v) % 2 == 0:
                raise InputError(400, "INVALID_PARAMS", f"{name} debe ser impar")
            v = int(v) if typ == "int" else float(v)
        out[name] = v
    return out


def decode_image(data: bytes):
    if not data:
        raise InputError(400, "EMPTY_FILE", "Archivo vacío")
    if len(data) > MAX_BYTES:
        raise InputError(413, "FILE_TOO_LARGE", f"Máximo {MAX_BYTES} bytes")
    if not (data[:8] == b"\x89PNG\r\n\x1a\n" or data[:3] == b"\xff\xd8\xff"):
        raise InputError(415, "INVALID_IMAGE_FORMAT", "Solo PNG o JPEG reales")
    try:
        im = Image.open(io.BytesIO(data))
        if im.width > MAX_W or im.height > MAX_H:
            raise InputError(422, "IMAGE_DIMENSIONS_EXCEEDED", f"Máximo {MAX_W}x{MAX_H}")
        im = im.convert("RGB")
    except InputError:
        raise
    except Exception:
        raise InputError(415, "CORRUPT_IMAGE", "Imagen corrupta o truncada")
    return np.ascontiguousarray(np.asarray(im, dtype=np.uint8))


def load_logo():
    """Recurso gráfico institucional (la biblioteca solo lo carga; la composición es en GPU)."""
    if os.path.exists(LOGO_PATH):
        return Image.open(LOGO_PATH).convert("RGBA")
    # Emblema institucional de respaldo con colores UPS si no se provee el logotipo oficial
    im = Image.new("RGBA", (400, 400), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    d.ellipse([10, 10, 390, 390], fill=(0, 60, 113, 255), outline=(242, 169, 0, 255), width=18)
    try:
        font = ImageFont.truetype("DejaVuSans-Bold.ttf", 130)
    except Exception:
        font = ImageFont.load_default()
    d.text((200, 200), "UPS", fill=(242, 169, 0, 255), font=font, anchor="mm")
    return im


LOGO = load_logo()


class Job:
    def __init__(self, request_id, filter_code, params, img):
        self.request_id, self.filter_code, self.params, self.img = request_id, filter_code, params, img
        self.future = Future()
        self.enqueued = time.perf_counter()


class GpuWorker(threading.Thread):
    """Único dueño del contexto CUDA. Procesa la cola en serie."""

    def __init__(self):
        super().__init__(daemon=True)
        self.q = queue.Queue(maxsize=MAX_QUEUE)
        self.ready = threading.Event()
        self.error = None
        self.info = {}

    def run(self):
        try:
            import pycuda.driver as cuda
            from pycuda.compiler import SourceModule
            cuda.init()
            if cuda.Device.count() == 0:
                raise RuntimeError("No se detectó ninguna GPU NVIDIA")
            dev = cuda.Device(0)
            self.ctx = dev.make_context()
            self.cuda = cuda
            self.mod = SourceModule(CUDA_SRC)
            self.k = {n: self.mod.get_function(n) for n in ["conv_rgb", "sobel", "emboss", "ups_duotone", "ups_logo_blend"]}
            self.c_mask, _ = self.mod.get_global("c_mask")
            free, total = cuda.mem_get_info()
            self.info = {"gpu": dev.name(), "compute_capability": ".".join(map(str, dev.compute_capability())),
                         "driver_version": cuda.get_driver_version(), "cuda_version": ".".join(map(str, cuda.get_version())),
                         "memory_total_mb": total // 2**20}
            log.info("GPU lista: %s", self.info)
        except Exception as e:
            self.error = f"{type(e).__name__}: {e}"
            log.error("GPU NO DISPONIBLE: %s", self.error)
            self.ready.set()
            return
        self.ready.set()
        while True:
            job = self.q.get()
            try:
                job.future.set_result(self.process(job))
            except Exception as e:
                job.future.set_exception(e)
            finally:
                self.q.task_done()

    def process(self, job):
        cuda = self.cuda
        img = job.img
        h, w = img.shape[:2]
        out = np.empty_like(img)
        d_in = d_out = d_logo = None
        launches = []
        try:
            d_in = cuda.mem_alloc(img.nbytes)
            d_out = cuda.mem_alloc(img.nbytes)
            cuda.memcpy_htod(d_in, img)                       # H2D
            grid = grid_for(w, h)
            f, p = job.filter_code, job.params
            if f in ("mean", "sharpen", "laplacian"):
                k, mask, absval = mask_for(f, p)
                cuda.memcpy_htod(self.c_mask, np.ascontiguousarray(mask.ravel(), dtype=np.float32))
            if f == "ups_brand":
                side = min(w, h)
                border = max(1, int(round(side * 0.02)))
                lsz = max(8, int(side * 0.22))
                logo = LOGO.copy()
                logo.thumbnail((lsz, lsz))
                logo_np = np.ascontiguousarray(np.asarray(logo, dtype=np.uint8))
                lh, lw = logo_np.shape[:2]
                margin = border + int(side * 0.02)
                pos = p["logo_position"]
                ox = {"bottom_right": w - lw - margin, "top_right": w - lw - margin, "bottom_left": margin,
                      "top_left": margin, "center": (w - lw) // 2}[pos]
                oy = {"bottom_right": h - lh - margin, "bottom_left": h - lh - margin, "top_right": margin,
                      "top_left": margin, "center": (h - lh) // 2}[pos]
                d_logo = cuda.mem_alloc(logo_np.nbytes)
                cuda.memcpy_htod(d_logo, logo_np)

            start, end = cuda.Event(), cuda.Event()
            start.record()
            if f in ("mean", "sharpen", "laplacian"):
                self.k["conv_rgb"](d_in, d_out, np.int32(w), np.int32(h), np.int32(k), np.int32(absval), block=BLOCK, grid=grid)
                launches.append(grid)
            elif f == "sobel":
                self.k["sobel"](d_in, d_out, np.int32(w), np.int32(h), np.float32(p["scale"]), block=BLOCK, grid=grid)
                launches.append(grid)
            elif f == "emboss":
                self.k["emboss"](d_in, d_out, np.int32(w), np.int32(h), np.float32(p["strength"]), block=BLOCK, grid=grid)
                launches.append(grid)
            elif f == "ups_brand":
                self.k["ups_duotone"](d_in, d_out, np.int32(w), np.int32(h), np.float32(p["intensity"]), np.int32(border), block=BLOCK, grid=grid)
                launches.append(grid)
                lgrid = grid_for(lw, lh)
                self.k["ups_logo_blend"](d_out, np.int32(w), np.int32(h), d_logo, np.int32(lw), np.int32(lh),
                                         np.int32(ox), np.int32(oy), np.float32(p["logo_opacity"]), block=BLOCK, grid=lgrid)
                launches.append(lgrid)
            end.record()
            end.synchronize()                                   # sincronización antes de medir
            gpu_ms = start.time_till(end)
            cuda.memcpy_dtoh(out, d_out)                        # D2H
        finally:
            for d in (d_in, d_out, d_logo):
                if d is not None:
                    d.free()
        per_block = BLOCK[0] * BLOCK[1] * BLOCK[2]
        threads = sum(per_block * g[0] * g[1] * g[2] for g in launches)
        return out, {"block": list(BLOCK), "grid": list(launches[0]), "threads_total": threads,
                     "kernel_launches": len(launches), "gpu_time_ms": round(gpu_ms, 4),
                     "all_grids": [list(g) for g in launches]}


worker = GpuWorker()
worker.start()
worker.ready.wait(timeout=120)
app = FastAPI(title="UPSGlam GPU Service (PyCUDA)")


def err(status, request_id, code, message, extra=None):
    body = {"request_id": request_id, "status": "REJECTED" if status == 503 and code == "QUEUE_FULL" else "FAILED",
            "error_code": code, "message": message, "block": None, "grid": None, "threads_total": None,
            "gpu_time_ms": None}
    if extra:
        body.update(extra)
    log.warning(json.dumps({"event": "error", "request_id": request_id, "code": code, "message": message}))
    return JSONResponse(status_code=status, content=body)


@app.get("/health")
def health():
    if worker.error or not worker.ready.is_set():
        return JSONResponse(status_code=503, content={"status": "GPU_UNAVAILABLE", "detail": worker.error or "iniciando"})
    return {"status": "UP", "queued": worker.q.qsize(), "max_queue": MAX_QUEUE, **worker.info}


@app.post("/process")
async def process(file: UploadFile = File(...), filter: str = Form(...), params: str = Form("{}"),
                  request_id: str = Form(...), user_id: str = Form("")):
    task_id = str(uuid.uuid4())
    if worker.error:
        return err(503, request_id, "GPU_UNAVAILABLE", f"GPU no disponible: {worker.error}")
    try:
        p = validate_params(filter, params)
        img = decode_image(await file.read())
    except InputError as e:
        return err(e.status, request_id, e.code, e.message)
    job = Job(request_id, filter, p, img)
    try:
        worker.q.put_nowait(job)
    except queue.Full:
        return err(503, request_id, "QUEUE_FULL", f"Cola GPU llena ({MAX_QUEUE})")
    try:
        out, m = await asyncio.wrap_future(job.future)
    except Exception as e:
        return err(500, request_id, "CUDA_ERROR", f"{type(e).__name__}: {e}")
    t_total = (time.perf_counter() - job.enqueued) * 1000
    buf = io.BytesIO()
    Image.fromarray(out).save(buf, format="PNG")
    h, w = img.shape[:2]
    log.info(json.dumps({"event": "kernel_done", "request_id": request_id, "task_id": task_id, "user_id": user_id,
                         "filter": filter, "params": p, "width": w, "height": h, **m,
                         "service_ms": round(t_total, 2), "gpu": worker.info.get("gpu")}))
    return {"request_id": request_id, "task_id": task_id, "status": "COMPLETED", "filter": filter, "params": p,
            "width": w, "height": h, **m, "gpu_time_unit": "ms", "gpu_name": worker.info.get("gpu"),
            "service_ms": round(t_total, 2), "result_png_base64": base64.b64encode(buf.getvalue()).decode()}
