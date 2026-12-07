"""Motor GPU: contexto CUDA, compilación de kernels propios y ejecución con métricas.

Reglas de diseño:
  * Un único contexto CUDA, creado y usado SOLO por el hilo worker que instancia
    esta clase (PyCUDA asocia el contexto al hilo que lo hace actual).
  * Sin GPU/driver/PyCUDA -> GpuUnavailableError con diagnóstico. No existe
    ruta de respaldo en CPU.
  * Memoria de dispositivo reservada por solicitud y liberada en ``finally``.
  * Tiempo GPU medido con eventos CUDA + sincronización.
"""
from __future__ import annotations

import math
import time
from typing import Callable

import numpy as np

from .config import Config
from .errors import GpuProcessingError, GpuUnavailableError
from .filters import (NEON_CYCLES, NEON_THRESHOLD, FilterSpec, mask_gaussian, mask_laplacian,
                      mask_mean, mask_sharpen, oleo_radius, ups_layout)


def _load_pycuda():
    try:
        import pycuda.driver as cuda  # noqa: WPS433
        from pycuda.compiler import SourceModule  # noqa: WPS433
    except ImportError as exc:  # PyCUDA no instalado
        raise GpuUnavailableError(
            "PyCUDA no está instalado o no se pudo importar. Instale CUDA Toolkit y "
            "'pip install pycuda' (o use la imagen Docker del servicio).",
            {"exception": repr(exc)}) from exc
    return cuda, SourceModule


class GpuEngine:
    def __init__(self, cfg: Config, log: Callable[..., None] | None = None):
        self.cfg = cfg
        self.log = log or (lambda *a, **k: None)
        cuda, SourceModule = _load_pycuda()
        self.cuda = cuda
        self.ctx = None
        try:
            cuda.init()
        except cuda.Error as exc:
            raise GpuUnavailableError(
                "No se pudo inicializar el driver CUDA. Verifique el controlador NVIDIA "
                "('nvidia-smi') y, en Docker, que el contenedor tenga acceso a la GPU "
                "(nvidia-container-toolkit + 'gpus' en compose).",
                {"exception": repr(exc)}) from exc

        count = cuda.Device.count()
        if count == 0:
            raise GpuUnavailableError("El driver CUDA no reporta ninguna GPU NVIDIA.")
        if cfg.cuda_device >= count:
            raise GpuUnavailableError(
                f"CUDA_DEVICE={cfg.cuda_device} no existe (GPUs detectadas: {count}).")

        self.dev = cuda.Device(cfg.cuda_device)
        self.ctx = self.dev.make_context()
        try:
            max_tpb = self.dev.get_attribute(cuda.device_attribute.MAX_THREADS_PER_BLOCK)
            if cfg.block_x * cfg.block_y > max_tpb or cfg.block_1d > max_tpb:
                raise GpuUnavailableError(
                    f"Bloque configurado ({cfg.block_x}x{cfg.block_y} / {cfg.block_1d}) excede "
                    f"MAX_THREADS_PER_BLOCK={max_tpb}.")
            src = cfg.kernels_path.read_text(encoding="utf-8")
            t0 = time.perf_counter()
            self.mod = SourceModule(src, no_extern_c=True, options=["-O3"])
            self.compile_s = time.perf_counter() - t0
            self.k = {name: self.mod.get_function(name) for name in (
                "conv2d", "conv2d_f32", "neon_edges", "neon_rainbow_edges", "neon_combine", "kuwahara",
                "chromatic_vignette", "sobel_rgb", "emboss_rgb", "edges_over_image", "ups_effect",
                "finalize_u8")}
            self.c_mask_ptr, self.c_mask_bytes = self.mod.get_global("c_mask")
            self._load_logo()
        except Exception:
            self.close()
            raise

    # ------------------------------------------------------------------ info
    def info(self) -> dict:
        cuda = self.cuda
        free, total = cuda.mem_get_info()
        cc = self.dev.compute_capability()
        drv = cuda.get_driver_version()
        return {
            "name": self.dev.name(),
            "compute_capability": f"{cc[0]}.{cc[1]}",
            "total_memory_mb": round(total / 2**20),
            "free_memory_mb": round(free / 2**20),
            "driver_cuda_version": f"{drv // 1000}.{(drv % 1000) // 10}",
            "pycuda_cuda_version": ".".join(map(str, cuda.get_version())),
            "multiprocessors": self.dev.get_attribute(cuda.device_attribute.MULTIPROCESSOR_COUNT),
            "block_2d": [self.cfg.block_x, self.cfg.block_y, 1],
            "block_1d": [self.cfg.block_1d, 1, 1],
            "kernel_compile_s": round(self.compile_s, 3),
            "ups_logo_loaded": self.logo_w > 0,
        }

    def close(self) -> None:
        if self.ctx is not None:
            try:
                if getattr(self, "d_logo", None) is not None:
                    self.d_logo.free()
                    self.d_logo = None
            except Exception:  # noqa: BLE001
                pass
            try:
                self.ctx.pop()
            except Exception:  # noqa: BLE001
                pass
            try:
                self.ctx.detach()
            except Exception:  # noqa: BLE001
                pass
            self.ctx = None

    # ------------------------------------------------------------- recursos
    def _load_logo(self) -> None:
        """Carga el logotipo con Pillow (solo lectura del recurso) y lo sube a GPU una vez."""
        self.logo_w = self.logo_h = 0
        self.d_logo = None
        path = self.cfg.logo_path
        if not path.exists():
            self.log("ups_logo_missing", path=str(path))
            return
        from PIL import Image  # noqa: WPS433
        with Image.open(path) as im:
            rgba = np.ascontiguousarray(np.asarray(im.convert("RGBA"), dtype=np.uint8))
        self.logo_h, self.logo_w = rgba.shape[:2]
        self.d_logo = self.cuda.mem_alloc(rgba.nbytes)
        self.cuda.memcpy_htod(self.d_logo, rgba)

    def _grid2d(self, w: int, h: int) -> tuple[tuple, tuple]:
        bx, by = self.cfg.block_x, self.cfg.block_y
        return (bx, by, 1), (math.ceil(w / bx), math.ceil(h / by), 1)

    def _grid1d(self, n: int) -> tuple[tuple, tuple]:
        b = self.cfg.block_1d
        return (b, 1, 1), (math.ceil(n / b), 1, 1)

    @staticmethod
    def estimate_bytes(spec: FilterSpec, w: int, h: int, params: dict) -> int:
        n = w * h
        rgb_in = 3 * n
        out_c = 1 if spec.output == "gray" else 3
        total = rgb_in + 4 * n * out_c + n * out_c  # entrada u8 + crudo f32 + salida u8
        if spec.id == "neon":
            total += 2 * 4 * 3 * n  # bordes f32 + brillo f32
        return total

    # ------------------------------------------------------------ ejecución
    def run(self, spec: FilterSpec, img: np.ndarray, params: dict, task_id: str = "-",
            return_raw: bool = False) -> tuple[np.ndarray, np.ndarray | None, dict]:
        """Ejecuta el filtro. ``img``: uint8 (H, W, 3) RGB contiguo.

        Devuelve (resultado_uint8, crudo_float32 | None, métricas).
        """
        cuda = self.cuda
        h, w = img.shape[:2]
        img = np.ascontiguousarray(img, dtype=np.uint8)
        out_c = 1 if spec.output == "gray" else 3
        n_out = w * h * out_c
        metrics = {
            "filter": spec.id, "width": w, "height": h, "channels_out": out_c,
            "block_dim": None, "grid_dim": None, "threads_launched": None,
            "kernel_launches": [], "gpu_time_ms": None, "h2d_ms": None, "d2h_ms": None,
            "timing_method": "cuda_events", "device": self.dev.name(),
        }

        # Comprobación de memoria ANTES de reservar/lanzar
        need = self.estimate_bytes(spec, w, h, params)
        free, _ = cuda.mem_get_info()
        if need > free * self.cfg.gpu_mem_safety:
            raise GpuProcessingError(
                "GPU_OUT_OF_MEMORY",
                f"Memoria GPU insuficiente: se requieren ~{need / 2**20:.1f} MB y hay "
                f"{free / 2**20:.1f} MB libres.", {"required_bytes": need, "free_bytes": int(free)})

        allocs = []

        def alloc(nbytes: int):
            a = cuda.mem_alloc(max(1, int(nbytes)))
            allocs.append(a)
            return a

        launched = False

        def launch(name: str, block: tuple, grid: tuple, *args):
            nonlocal launched
            self.k[name](*args, block=block, grid=grid[:2] if grid[2] == 1 else grid)
            launched = True
            threads = block[0] * block[1] * block[2] * grid[0] * grid[1] * grid[2]
            rec = {"kernel": name, "block": list(block), "grid": list(grid), "threads": threads}
            metrics["kernel_launches"].append(rec)
            self.log("kernel_launch", task_id=task_id, **rec)

        i32, f32 = np.int32, np.float32
        W, H = i32(w), i32(h)
        try:
            ev_h2d0, ev_h2d1 = cuda.Event(), cuda.Event()
            ev_k0, ev_k1 = cuda.Event(), cuda.Event()
            ev_d2h0, ev_d2h1 = cuda.Event(), cuda.Event()

            d_src = alloc(img.nbytes)
            d_raw = alloc(4 * n_out)
            d_out = alloc(n_out)

            # ---- Transferencia host -> device (imagen + máscara constante)
            ev_h2d0.record()
            cuda.memcpy_htod(d_src, img)
            mask = None
            if spec.id == "media":
                mask = mask_mean(params["kernel_size"])
            elif spec.id == "nitidez":
                mask = mask_sharpen(params["amount"])
            elif spec.id == "laplaciano":
                mask = mask_laplacian(params["variant"])
            elif spec.id == "neon":
                mask = mask_gaussian(params["glow"])
            if mask is not None:
                assert mask.nbytes <= self.c_mask_bytes
                cuda.memcpy_htod(self.c_mask_ptr, np.ascontiguousarray(mask.ravel(), dtype=np.float32))
            ev_h2d1.record()

            b2, g2 = self._grid2d(w, h)
            fin_scale, fin_offset, fin_abs = 1.0, 0.0, 0

            # ---- Kernels (conjunto medido con eventos)
            ev_k0.record()
            if spec.id in ("media", "nitidez", "laplaciano"):
                k = mask.shape[0]
                launch("conv2d", b2, g2, d_src, d_raw, W, H, i32(3), i32(k))
                if spec.id == "laplaciano":
                    if params["mode"] == "color":
                        b1, g1 = self._grid1d(n_out)
                        launch("edges_over_image", b1, g1, d_src, d_raw, i32(n_out),
                               f32(params["background"]))
                    elif params["mode"] == "abs":
                        fin_abs = 1
                    else:
                        fin_offset = 128.0
            elif spec.id == "neon":
                d_edges = alloc(4 * 3 * w * h)
                d_glow = alloc(4 * 3 * w * h)
                bg = params["background"]
                if params["style"] == "arcoiris":
                    launch("neon_rainbow_edges", b2, g2, d_src, d_edges, W, H, f32(params["intensity"]),
                           f32(NEON_THRESHOLD), f32(NEON_CYCLES))
                    bg = 0.5 * bg   # fondo más oscuro para que resalten los colores
                else:
                    launch("neon_edges", b2, g2, d_src, d_edges, W, H, f32(params["intensity"]))
                launch("conv2d_f32", b2, g2, d_edges, d_glow, W, H, i32(3), i32(mask.shape[0]))
                launch("neon_combine", b2, g2, d_src, d_edges, d_glow, d_raw, W, H,
                       f32(bg), f32(params["glow_strength"]))
            elif spec.id == "oleo":
                r_eff = oleo_radius(params["radius"], w, h)
                metrics["oleo_radius_effective"] = r_eff
                launch("kuwahara", b2, g2, d_src, d_raw, W, H, i32(r_eff), f32(params["saturation"]))
            elif spec.id == "aberracion":
                launch("chromatic_vignette", b2, g2, d_src, d_raw, W, H,
                       f32(params["strength"]), f32(params["vignette"]))
            elif spec.id == "sobel":
                if params["mode"] == "color":
                    # bordes a media intensidad sumados sobre la foto atenuada (no satura)
                    launch("sobel_rgb", b2, g2, d_src, d_raw, W, H, f32(0.5 * params["scale"]))
                    b1, g1 = self._grid1d(n_out)
                    launch("edges_over_image", b1, g1, d_src, d_raw, i32(n_out),
                           f32(params["background"]))
                else:
                    launch("sobel_rgb", b2, g2, d_src, d_raw, W, H, f32(params["scale"]))
            elif spec.id == "relieve":
                launch("emboss_rgb", b2, g2, d_src, d_raw, W, H, f32(params["strength"]))
            elif spec.id == "ups":
                lay = ups_layout(w, h, self.logo_w, self.logo_h, params)
                metrics["ups_layout"] = lay
                c1 = [f32(c) for c in self.cfg.ups_blue]
                c2 = [f32(c) for c in self.cfg.ups_yellow]
                d_logo = self.d_logo if self.d_logo is not None else alloc(4)
                launch("ups_effect", b2, g2, d_src, d_raw, W, H,
                       d_logo, i32(self.logo_w), i32(self.logo_h),
                       i32(lay["box_x"]), i32(lay["box_y"]), i32(lay["box_w"]), i32(lay["box_h"]),
                       i32(lay["band_h"]), f32(lay["band_alpha"]),
                       f32(params["intensity"]), f32(params["logo_opacity"]),
                       *c1, *c2)
            else:  # pragma: no cover - validado antes
                raise GpuProcessingError("UNKNOWN_FILTER", spec.id)

            b1, g1 = self._grid1d(n_out)
            launch("finalize_u8", b1, g1, d_raw, d_out, i32(n_out),
                   f32(fin_scale), f32(fin_offset), i32(fin_abs))
            ev_k1.record()
            ev_k1.synchronize()  # espera a que terminen TODOS los kernels

            # ---- Transferencia device -> host
            out = np.empty(n_out, dtype=np.uint8)
            raw = np.empty(n_out, dtype=np.float32) if return_raw else None
            ev_d2h0.record()
            cuda.memcpy_dtoh(out, d_out)
            if raw is not None:
                cuda.memcpy_dtoh(raw, d_raw)
            ev_d2h1.record()
            ev_d2h1.synchronize()

            metrics["h2d_ms"] = round(ev_h2d0.time_till(ev_h2d1), 4)
            metrics["gpu_time_ms"] = round(ev_k0.time_till(ev_k1), 4)
            metrics["d2h_ms"] = round(ev_d2h0.time_till(ev_d2h1), 4)
            main = metrics["kernel_launches"][0]
            metrics["block_dim"] = main["block"]
            metrics["grid_dim"] = main["grid"]
            metrics["threads_launched"] = sum(r["threads"] for r in metrics["kernel_launches"])

            shape = (h, w) if out_c == 1 else (h, w, 3)
            return out.reshape(shape), (raw.reshape(shape) if raw is not None else None), metrics

        except GpuProcessingError:
            raise
        except cuda.MemoryError as exc:
            raise GpuProcessingError("GPU_OUT_OF_MEMORY", f"Sin memoria GPU: {exc}",
                                     {"partial_metrics": metrics}, fatal=False,
                                     launched=launched) from exc
        except cuda.Error as exc:
            # LaunchError / errores "pegajosos": el contexto debe recrearse.
            raise GpuProcessingError("GPU_KERNEL_ERROR", f"Error CUDA durante el procesamiento: {exc}",
                                     {"partial_metrics": metrics}, fatal=True,
                                     launched=launched) from exc
        finally:
            for a in allocs:
                try:
                    a.free()
                except Exception:  # noqa: BLE001
                    pass
