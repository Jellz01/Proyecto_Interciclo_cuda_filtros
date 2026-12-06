"""Configuración por variables de entorno (sin secretos en el código)."""
from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent.parent


def _int(name: str, default: int) -> int:
    return int(os.getenv(name, default))


def _float(name: str, default: float) -> float:
    return float(os.getenv(name, default))


def _rgb(name: str, default: tuple[int, int, int]) -> tuple[int, int, int]:
    raw = os.getenv(name)
    if not raw:
        return default
    raw = raw.strip().lstrip("#")
    return tuple(int(raw[i:i + 2], 16) for i in (0, 2, 4))  # type: ignore[return-value]


@dataclass(frozen=True)
class Config:
    # Límites de entrada
    max_upload_mb: float = _float("MAX_UPLOAD_MB", 10)
    max_width: int = _int("MAX_IMAGE_WIDTH", 4096)
    max_height: int = _int("MAX_IMAGE_HEIGHT", 4096)
    max_pixels: int = _int("MAX_IMAGE_PIXELS", 4096 * 4096)
    min_side: int = _int("MIN_IMAGE_SIDE", 8)

    # Política de concurrencia: un worker GPU + cola FIFO acotada
    queue_max: int = _int("QUEUE_MAX", 16)
    sync_wait_timeout_s: float = _float("SYNC_WAIT_TIMEOUT_S", 60)

    # GPU
    cuda_device: int = _int("CUDA_DEVICE", 0)
    block_x: int = _int("BLOCK_X", 16)
    block_y: int = _int("BLOCK_Y", 16)
    block_1d: int = _int("BLOCK_1D", 256)
    gpu_mem_safety: float = _float("GPU_MEM_SAFETY", 0.85)  # fracción usable de memoria libre

    # Resultados temporales
    data_dir: Path = Path(os.getenv("DATA_DIR", str(BASE_DIR / "data")))
    result_ttl_s: int = _int("RESULT_TTL_S", 1800)
    max_tasks_in_memory: int = _int("MAX_TASKS_IN_MEMORY", 5000)

    # Integración
    internal_token: str = os.getenv("INTERNAL_TOKEN", "")
    backend_callback_url: str = os.getenv("BACKEND_CALLBACK_URL", "")
    log_dir: Path = Path(os.getenv("LOG_DIR", str(BASE_DIR / "logs")))
    log_level: str = os.getenv("LOG_LEVEL", "INFO")

    # Efecto UPS
    logo_path: Path = Path(os.getenv("UPS_LOGO_PATH", str(BASE_DIR / "assets" / "ups_logo.png")))
    ups_blue: tuple = _rgb("UPS_COLOR_BLUE", (0, 58, 112))
    ups_yellow: tuple = _rgb("UPS_COLOR_YELLOW", (253, 185, 19))

    kernels_path: Path = BASE_DIR / "app" / "kernels.cu"
