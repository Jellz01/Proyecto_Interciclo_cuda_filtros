"""Catálogo de filtros/efectos: parámetros permitidos, validación y máscaras.

Este módulo NO procesa imágenes: solo describe los filtros y construye los
coeficientes que se copian a memoria constante de la GPU. El procesamiento
ocurre exclusivamente en los kernels de ``kernels.cu`` (ver ``gpu_engine.py``).
"""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any

import numpy as np

from .errors import ServiceError

# Colores institucionales (RGB). Verifique con el manual de marca de la UPS y
# ajústelos por variables de entorno si es necesario (ver config.py).
UPS_BLUE_DEFAULT = (0, 58, 112)      # #003A70
UPS_YELLOW_DEFAULT = (253, 185, 19)  # #FDB913
LOGO_POSITIONS = ("bottom_right", "bottom_left", "top_right", "top_left", "center")


@dataclass(frozen=True)
class Param:
    type: str                      # "int" | "float" | "choice" | "bool"
    default: Any
    description: str
    min: float | None = None
    max: float | None = None
    choices: tuple | None = None
    odd: bool = False

    def to_dict(self) -> dict:
        d = {"type": self.type, "default": self.default, "description": self.description}
        if self.min is not None:
            d["min"] = self.min
        if self.max is not None:
            d["max"] = self.max
        if self.choices is not None:
            d["choices"] = list(self.choices)
        if self.odd:
            d["odd"] = True
        return d


@dataclass(frozen=True)
class FilterSpec:
    id: str
    name: str
    category: str                  # "convolucion" | "transformacion" | "composicion" | combinaciones
    description: str
    output: str                    # "rgb" | "gray"
    params: dict[str, Param] = field(default_factory=dict)

    def to_dict(self) -> dict:
        return {
            "id": self.id,
            "name": self.name,
            "category": self.category,
            "description": self.description,
            "output": self.output,
            "params": {k: p.to_dict() for k, p in self.params.items()},
        }


FILTERS: dict[str, FilterSpec] = {
    "media": FilterSpec(
        id="media",
        name="Media (desenfoque)",
        category="convolucion",
        description="Promedio de la vecindad k x k en cada canal RGB.",
        output="rgb",
        params={
            "kernel_size": Param("int", 5, "Tamaño de la máscara (impar)", min=3, max=31, odd=True),
        },
    ),
    "nitidez": FilterSpec(
        id="nitidez",
        name="Nitidez",
        category="convolucion",
        description="Realce: identidad + amount * Laplaciano negativo (4 vecinos), por canal RGB.",
        output="rgb",
        params={
            "amount": Param("float", 1.0, "Intensidad del realce", min=0.1, max=5.0),
        },
    ),
    "laplaciano": FilterSpec(
        id="laplaciano",
        name="Laplaciano (bordes)",
        category="convolucion",
        description=("Segunda derivada aplicada a cada canal RGB. Modo 'color' (por defecto): bordes |v| "
                     "sumados sobre la foto atenuada (background × C + |v|), resultado a color."),
        output="rgb",
        params={
            "variant": Param("choice", "4", "Vecindad: 4 u 8 vecinos", choices=("4", "8")),
            "mode": Param("choice", "color", "Visualización: bordes sobre la foto, |v| o v+128",
                          choices=("color", "abs", "offset")),
            "background": Param("float", 0.7, "Cuánto se ve la foto bajo los bordes (modo color)",
                                min=0.0, max=1.0),
        },
    ),
    "neon": FilterSpec(
        id="neon",
        name="Neón",
        category="convolucion+composicion",
        description=("Bordes brillantes + brillo (desenfoque gaussiano de los bordes) sobre la imagen "
                     "oscurecida. Estilo 'arcoiris' (por defecto): Sobel sobre la luminancia y cada borde "
                     "pintado con un tono del arcoíris; 'original': Sobel por canal con el color de la foto."),
        output="rgb",
        params={
            "style": Param("choice", "arcoiris", "Color de los bordes: arcoíris o el de la foto",
                           choices=("arcoiris", "original")),
            "intensity": Param("float", 1.5, "Ganancia de los bordes", min=0.5, max=4.0),
            "glow": Param("int", 4, "Radio del brillo gaussiano (px)", min=1, max=10),
            "glow_strength": Param("float", 1.5, "Intensidad del brillo", min=0.0, max=3.0),
            "background": Param("float", 0.15, "Cuánto se ve la imagen original de fondo", min=0.0, max=0.6),
        },
    ),
    "oleo": FilterSpec(
        id="oleo",
        name="Óleo (Kuwahara)",
        category="transformacion",
        description=("Filtro no lineal: cada píxel toma el color medio del cuadrante vecino de menor "
                     "varianza. Aspecto de pintura que conserva bordes. El radio se escala con la "
                     "resolución (referencia 720 px, máx. 16) y se aumenta la saturación."),
        output="rgb",
        params={
            "radius": Param("int", 4, "Radio de los cuadrantes a 720 px (se escala con la imagen)",
                            min=2, max=8),
            "saturation": Param("float", 1.35, "Saturación del color (1 = sin cambio)", min=0.0, max=2.0),
        },
    ),
    "aberracion": FilterSpec(
        id="aberracion",
        name="Aberración cromática + viñeta",
        category="transformacion",
        description=("Desplaza el canal rojo hacia afuera y el azul hacia adentro desde el centro "
                     "(muestreo bilineal) y oscurece las esquinas."),
        output="rgb",
        params={
            "strength": Param("float", 0.012, "Desplazamiento relativo de canales", min=0.0, max=0.05),
            "vignette": Param("float", 0.55, "Oscurecimiento en las esquinas", min=0.0, max=1.0),
        },
    ),
    "sobel": FilterSpec(
        id="sobel",
        name="Bordes Sobel",
        category="convolucion",
        description=("Dos máscaras 3x3 (Gx, Gy) aplicadas a cada canal RGB; magnitud G = sqrt(Gx²+Gy²). "
                     "Modo 'color' (por defecto): background × C + 0.5·scale·G (bordes sobre la foto); "
                     "modo 'edges': scale·G sobre negro."),
        output="rgb",
        params={
            "scale": Param("float", 1.0, "Ganancia de la magnitud", min=0.25, max=4.0),
            "mode": Param("choice", "color", "Visualización: bordes sobre la foto o solo bordes",
                          choices=("color", "edges")),
            "background": Param("float", 0.7, "Cuánto se ve la foto bajo los bordes (modo color)",
                                min=0.0, max=1.0),
        },
    ),
    "relieve": FilterSpec(
        id="relieve",
        name="Relieve (emboss)",
        category="convolucion",
        description=("Relieve a color: a cada canal RGB se le suma strength × la derivada direccional "
                     "[-2,-1,0;-1,0,1;0,1,2] (con strength=1 equivale a la máscara [-2,-1,0;-1,1,1;0,1,2])."),
        output="rgb",
        params={
            "strength": Param("float", 1.0, "Intensidad del relieve", min=0.5, max=3.0),
        },
    ),
    "ups": FilterSpec(
        id="ups",
        name="Identidad UPS",
        category="composicion",
        description=("Duotono azul/amarillo institucional, franja azul inferior y logotipo UPS "
                     "compuesto con mezcla alfa (todo en GPU)."),
        output="rgb",
        params={
            "intensity": Param("float", 0.85, "Peso del duotono frente al original", min=0.0, max=1.0),
            "logo_opacity": Param("float", 0.9, "Opacidad del logotipo", min=0.0, max=1.0),
            "logo_scale": Param("float", 0.22, "Alto del logo / lado menor de la imagen", min=0.05, max=0.5),
            "band": Param("bool", True, "Dibujar franja institucional inferior"),
            "logo_position": Param("choice", "bottom_right", "Posición del logotipo",
                                   choices=LOGO_POSITIONS),
        },
    ),
}


def catalog() -> list[dict]:
    return [f.to_dict() for f in FILTERS.values()]


def get_filter(filter_id: str | None) -> FilterSpec:
    if not filter_id:
        raise ServiceError("MISSING_FILTER", "Debe indicar el campo 'filter'.", 400,
                           {"available": list(FILTERS)})
    spec = FILTERS.get(str(filter_id).strip().lower())
    if spec is None:
        raise ServiceError("UNKNOWN_FILTER", f"Filtro desconocido: '{filter_id}'.", 400,
                           {"available": list(FILTERS)})
    return spec


def _coerce(name: str, p: Param, raw: Any) -> Any:
    def bad(msg: str):
        raise ServiceError("INVALID_PARAMS", f"Parámetro '{name}': {msg}", 400,
                           {"param": name, "value": raw, "spec": p.to_dict()})

    if p.type == "int":
        if isinstance(raw, bool):
            bad("debe ser entero")
        try:
            f = float(raw)
        except (TypeError, ValueError):
            bad("debe ser entero")
        if not f.is_integer():
            bad("debe ser entero")
        v = int(f)
    elif p.type == "float":
        if isinstance(raw, bool):
            bad("debe ser numérico")
        try:
            v = float(raw)
        except (TypeError, ValueError):
            bad("debe ser numérico")
        if not np.isfinite(v):
            bad("debe ser finito")
    elif p.type == "bool":
        if isinstance(raw, bool):
            v = raw
        elif str(raw).strip().lower() in ("true", "1", "yes", "si", "sí"):
            v = True
        elif str(raw).strip().lower() in ("false", "0", "no"):
            v = False
        else:
            bad("debe ser booleano (true/false)")
    elif p.type == "choice":
        v = str(raw).strip().lower()
        if v not in p.choices:
            bad(f"valores permitidos: {list(p.choices)}")
        return v
    else:  # pragma: no cover
        bad("tipo no soportado")

    if p.min is not None and v < p.min:
        bad(f"mínimo {p.min}")
    if p.max is not None and v > p.max:
        bad(f"máximo {p.max}")
    if p.odd and v % 2 == 0:
        bad("debe ser impar")
    return v


def validate_params(spec: FilterSpec, raw: dict | None) -> dict:
    """Devuelve parámetros limpios (con valores por defecto) o lanza ServiceError."""
    raw = raw or {}
    if not isinstance(raw, dict):
        raise ServiceError("INVALID_PARAMS", "'params' debe ser un objeto JSON.", 400)
    unknown = sorted(set(raw) - set(spec.params))
    if unknown:
        raise ServiceError("INVALID_PARAMS",
                           f"Parámetros no permitidos para '{spec.id}': {unknown}", 400,
                           {"allowed": list(spec.params)})
    clean = {}
    for name, p in spec.params.items():
        clean[name] = _coerce(name, p, raw[name]) if name in raw else p.default
    return clean


# ----------------------------------------------------------------------------
# Máscaras (coeficientes) que se copian a memoria constante
# ----------------------------------------------------------------------------
OLEO_REF_SIZE = 720   # px: a esta resolución el radio se usa tal cual
OLEO_MAX_RADIUS = 16
NEON_THRESHOLD = 10.0  # neón arcoíris: umbral de magnitud (quita el ruido de fondo)
NEON_CYCLES = 1.5      # neón arcoíris: vueltas del arcoíris a lo largo de la diagonal


def oleo_radius(radius: int, width: int, height: int) -> int:
    """Radio efectivo del óleo: crece con la resolución para que el efecto se note igual
    en una foto de celular que en una pequeña."""
    scaled = int(radius * max(width, height) / OLEO_REF_SIZE + 0.5)
    return min(OLEO_MAX_RADIUS, max(radius, scaled))


def mask_mean(k: int) -> np.ndarray:
    return np.full((k, k), 1.0 / (k * k), dtype=np.float32)


def mask_sharpen(amount: float) -> np.ndarray:
    a = float(amount)
    return np.array([[0.0, -a, 0.0],
                     [-a, 1.0 + 4.0 * a, -a],
                     [0.0, -a, 0.0]], dtype=np.float32)


def mask_gaussian(radius: int) -> np.ndarray:
    """Máscara gaussiana normalizada (2r+1)x(2r+1), sigma = r/2 (mínimo 0.5)."""
    sigma = max(radius / 2.0, 0.5)
    ax = np.arange(-radius, radius + 1, dtype=np.float64)
    g = np.exp(-(ax[:, None] ** 2 + ax[None, :] ** 2) / (2 * sigma * sigma))
    return (g / g.sum()).astype(np.float32)


def mask_laplacian(variant: str) -> np.ndarray:
    if variant == "8":
        return np.array([[1, 1, 1], [1, -8, 1], [1, 1, 1]], dtype=np.float32)
    return np.array([[0, 1, 0], [1, -4, 1], [0, 1, 0]], dtype=np.float32)


def ups_layout(width: int, height: int, logo_w: int, logo_h: int, params: dict) -> dict:
    """Geometría del efecto UPS (rectángulo del logo y franja), calculada en host.

    Solo son enteros de posición; el muestreo y la mezcla se hacen en GPU.
    """
    short = min(width, height)
    margin = max(1, int(round(0.03 * short)))
    box_h = max(1, int(round(params["logo_scale"] * short)))
    box_w = max(1, int(round(box_h * logo_w / logo_h))) if logo_h else 0
    box_w = min(box_w, width - 2 * margin) if width > 2 * margin else min(box_w, width)
    pos = params.get("logo_position", "bottom_right")
    band_h = min(height, box_h + 2 * margin) if params["band"] else 0
    if pos == "center":
        box_x = max(0, (width - box_w) // 2)
        box_y = max(0, (height - box_h) // 2)
    else:
        box_x = margin if pos.endswith("_left") else max(0, width - margin - box_w)
        if pos.startswith("top_"):
            box_y = min(margin, max(0, height - box_h))
        elif params["band"]:
            box_y = max(0, height - band_h + (band_h - box_h) // 2)
        else:
            box_y = max(0, height - margin - box_h)
    return {"box_x": box_x, "box_y": box_y, "box_w": box_w, "box_h": box_h,
            "band_h": band_h, "band_alpha": 0.75, "margin": margin}
