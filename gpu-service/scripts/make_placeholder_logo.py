"""Genera assets/ups_logo.png PROVISIONAL (círculo azul/amarillo con 'UPS').

Reemplácelo por el logotipo oficial de la UPS en PNG con transparencia
(mismo nombre de archivo). El efecto toma cualquier PNG RGBA.
"""
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

BLUE, YELLOW = (0, 58, 112, 255), (253, 185, 19, 255)
S = 512
out = Path(__file__).resolve().parents[1] / "assets" / "ups_logo.png"
im = Image.new("RGBA", (S, S), (0, 0, 0, 0))
d = ImageDraw.Draw(im)
d.ellipse((8, 8, S - 8, S - 8), fill=YELLOW)
d.ellipse((40, 40, S - 40, S - 40), fill=BLUE)
font = ImageFont.load_default(size=170)
d.text((S / 2, S / 2), "UPS", font=font, fill=YELLOW, anchor="mm")
im.save(out)
print("logo provisional ->", out)
