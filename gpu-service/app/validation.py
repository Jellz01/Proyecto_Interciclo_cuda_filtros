"""Validación de archivos de imagen: formato real, tamaño y dimensiones.

Pillow se usa solo para leer/decodificar/convertir (permitido por el enunciado).
"""
from __future__ import annotations

import io
import warnings

import numpy as np
from PIL import Image, ImageOps, UnidentifiedImageError

from .config import Config
from .errors import ServiceError

ALLOWED_FORMATS = {"JPEG", "PNG", "BMP", "WEBP"}


def check_upload(data: bytes, cfg: Config) -> dict:
    """Valida sin decodificar todos los píxeles. Devuelve {format, width, height}."""
    if not data:
        raise ServiceError("EMPTY_FILE", "No se recibió ninguna imagen (campo 'image').", 400)
    max_bytes = int(cfg.max_upload_mb * 1024 * 1024)
    if len(data) > max_bytes:
        raise ServiceError("FILE_TOO_LARGE",
                           f"El archivo pesa {len(data) / 2**20:.2f} MB; máximo {cfg.max_upload_mb} MB.",
                           413, {"bytes": len(data), "max_bytes": max_bytes})
    try:
        with warnings.catch_warnings():
            warnings.simplefilter("error", Image.DecompressionBombWarning)
            with Image.open(io.BytesIO(data)) as im:
                fmt = im.format
                w, h = im.size
                im.verify()  # integridad de la estructura del archivo
    except (UnidentifiedImageError, Image.DecompressionBombError, Image.DecompressionBombWarning) as exc:
        raise ServiceError("INVALID_IMAGE",
                           "El archivo no es una imagen válida (se verifica el contenido real, "
                           "no la extensión).", 400, {"reason": type(exc).__name__}) from exc
    except Exception as exc:  # noqa: BLE001 - archivo truncado/corrupto
        raise ServiceError("INVALID_IMAGE", "La imagen está dañada o incompleta.", 400,
                           {"reason": str(exc)[:200]}) from exc

    if fmt not in ALLOWED_FORMATS:
        raise ServiceError("UNSUPPORTED_FORMAT", f"Formato '{fmt}' no soportado.", 415,
                           {"allowed": sorted(ALLOWED_FORMATS)})
    _check_dims(w, h, cfg)
    return {"format": fmt, "width": w, "height": h}


def _check_dims(w: int, h: int, cfg: Config) -> None:
    lim = {"max_width": cfg.max_width, "max_height": cfg.max_height,
           "max_pixels": cfg.max_pixels, "min_side": cfg.min_side}
    if w < cfg.min_side or h < cfg.min_side:
        raise ServiceError("IMAGE_TOO_SMALL", f"Imagen {w}x{h}: lado mínimo {cfg.min_side} px.", 400, lim)
    if w > cfg.max_width or h > cfg.max_height or w * h > cfg.max_pixels:
        raise ServiceError("IMAGE_TOO_LARGE",
                           f"Imagen {w}x{h} supera el límite ({cfg.max_width}x{cfg.max_height}, "
                           f"{cfg.max_pixels} píxeles).", 413, lim)


def decode_rgb(data: bytes, cfg: Config) -> np.ndarray:
    """Decodifica a uint8 (H, W, 3) RGB respetando la orientación EXIF (fotos de móvil).

    El canal alfa, si existe, se descarta (se compone sobre blanco).
    """
    try:
        with Image.open(io.BytesIO(data)) as im:
            im = ImageOps.exif_transpose(im)
            if im.mode in ("RGBA", "LA") or (im.mode == "P" and "transparency" in im.info):
                rgba = im.convert("RGBA")
                bg = Image.new("RGBA", rgba.size, (255, 255, 255, 255))
                im = Image.alpha_composite(bg, rgba)
            arr = np.asarray(im.convert("RGB"), dtype=np.uint8)
    except Exception as exc:  # noqa: BLE001
        raise ServiceError("INVALID_IMAGE", "No se pudo decodificar la imagen.", 400,
                           {"reason": str(exc)[:200]}) from exc
    h, w = arr.shape[:2]
    _check_dims(w, h, cfg)  # la rotación EXIF puede intercambiar ancho/alto
    return np.ascontiguousarray(arr)
