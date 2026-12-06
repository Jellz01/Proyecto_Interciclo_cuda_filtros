"""Genera imágenes de prueba sintéticas reproducibles en sample_images/.

Puede añadir fotos reales propias (JPG/PNG) a la misma carpeta para las
pruebas con "imágenes representativas".
"""
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

OUT = Path(__file__).resolve().parents[1] / "sample_images"
SIZES = {"vga": (640, 480), "hd": (1280, 720), "fhd": (1920, 1080), "4k": (3840, 2160)}


def scene(w: int, h: int, seed: int = 0) -> Image.Image:
    rng = np.random.default_rng(seed)
    y, x = np.mgrid[0:h, 0:w].astype(np.float32)
    base = np.stack([255 * x / w, 255 * y / h, 255 * (1 - x / w) * (y / h)], axis=-1)
    base += rng.normal(0, 8, base.shape)
    im = Image.fromarray(np.clip(base, 0, 255).astype(np.uint8))
    d = ImageDraw.Draw(im)
    s = min(w, h)
    d.rectangle((w * 0.1, h * 0.1, w * 0.35, h * 0.45), fill=(240, 240, 240), outline=(0, 0, 0), width=max(2, s // 150))
    d.ellipse((w * 0.5, h * 0.2, w * 0.5 + s * 0.35, h * 0.2 + s * 0.35), fill=(200, 30, 40))
    for i in range(0, w, max(8, w // 40)):
        d.line((i, h * 0.75, i, h * 0.95), fill=(0, 0, 0) if (i // max(8, w // 40)) % 2 else (255, 255, 255), width=max(1, w // 160))
    return im


if __name__ == "__main__":
    OUT.mkdir(exist_ok=True)
    for name, (w, h) in SIZES.items():
        scene(w, h).save(OUT / f"escena_{name}_{w}x{h}.jpg", quality=92)
    for i, user in enumerate(("usuario_a", "usuario_b")):
        scene(800, 600, seed=100 + i).rotate(90 * i, expand=True).save(OUT / f"{user}.jpg", quality=92)
    (OUT / "no_es_imagen.jpg").write_bytes(b"Esto es texto, no una imagen JPEG.\n" * 20)
    Image.new("RGB", (5000, 5000), (128, 128, 128)).save(OUT / "demasiado_grande_5000x5000.png")
    print("Imágenes en", OUT)
