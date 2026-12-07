"""Implementaciones de referencia en NumPy (ORÁCULO DE PRUEBAS).

Solo se usan en las pruebas para comparar los valores que producen los kernels
(antes del recorte). El servicio NUNCA las usa para procesar solicitudes.
Reproducen exactamente la semántica de kernels.cu: bordes replicados, float32,
redondeo half-to-even (rintf == np.rint) y recorte final a [0,255].
"""
from __future__ import annotations

import math

import numpy as np

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from app.filters import (NEON_CYCLES, NEON_THRESHOLD, mask_gaussian, mask_laplacian,  # noqa: E402
                         mask_mean, mask_sharpen, oleo_radius, ups_layout)

F = np.float32


def correlate(src: np.ndarray, mask: np.ndarray) -> np.ndarray:
    """Correlación 2D con bordes replicados. src: (H,W) o (H,W,C) uint8 -> float32."""
    k = mask.shape[0]
    r = k // 2
    a = src.astype(F)
    if a.ndim == 2:
        a = a[..., None]
    p = np.pad(a, ((r, r), (r, r), (0, 0)), mode="edge")
    h, w = a.shape[:2]
    out = np.zeros_like(a, dtype=F)
    for ky in range(k):
        for kx in range(k):
            out += F(mask[ky, kx]) * p[ky:ky + h, kx:kx + w]
    return out[..., 0] if src.ndim == 2 else out


def sobel_rgb(img: np.ndarray, gain: float) -> np.ndarray:
    """Sobel por canal: gain * sqrt(Gx^2+Gy^2) / 4."""
    gx = correlate(img, np.array([[-1, 0, 1], [-2, 0, 2], [-1, 0, 1]], F))
    gy = correlate(img, np.array([[-1, -2, -1], [0, 0, 0], [1, 2, 1]], F))
    return (F(gain) * np.sqrt(gx * gx + gy * gy) * F(0.25)).astype(F)


def sobel_color(img: np.ndarray, scale: float) -> np.ndarray:
    """Sobel por canal RGB: scale * sqrt(Gx^2+Gy^2) (bordes de color)."""
    gx = correlate(img, np.array([[-1, 0, 1], [-2, 0, 2], [-1, 0, 1]], F))
    gy = correlate(img, np.array([[-1, -2, -1], [0, 0, 0], [1, 2, 1]], F))
    return (F(scale) * np.sqrt(gx * gx + gy * gy)).astype(F)


def emboss_color(img: np.ndarray, strength: float) -> np.ndarray:
    """Relieve a color: C + strength * (D * C) por canal, D = [-2 -1 0; -1 0 1; 0 1 2]."""
    d = correlate(img, np.array([[-2, -1, 0], [-1, 0, 1], [0, 1, 2]], F))
    return (img.astype(F) + F(strength) * d).astype(F)


def correlate_f(src: np.ndarray, mask: np.ndarray) -> np.ndarray:
    """Correlación 2D sobre float32 (H,W,C) con bordes replicados."""
    k = mask.shape[0]
    r = k // 2
    p = np.pad(src.astype(F), ((r, r), (r, r), (0, 0)), mode="edge")
    h, w = src.shape[:2]
    out = np.zeros(src.shape, F)
    for ky in range(k):
        for kx in range(k):
            out += F(mask[ky, kx]) * p[ky:ky + h, kx:kx + w]
    return out


def neon_rainbow_edges(img: np.ndarray, gain: float, thr: float, cycles: float) -> np.ndarray:
    a = img.astype(F)
    lum = (F(0.299) * a[..., 0] + F(0.587) * a[..., 1] + F(0.114) * a[..., 2]).astype(F)
    gx = correlate_f(lum[..., None], np.array([[-1, 0, 1], [-2, 0, 2], [-1, 0, 1]], F))[..., 0]
    gy = correlate_f(lum[..., None], np.array([[-1, -2, -1], [0, 0, 0], [1, 2, 1]], F))[..., 0]
    m = F(gain) * np.sqrt(gx * gx + gy * gy) * F(0.25)
    t = (F(1) - np.clip((m - F(thr)) / F(255.0 - thr), 0, 1)).astype(F)
    e = (F(255) * (F(1) - t * t * t)).astype(F)
    h, w = lum.shape
    yy, xx = np.mgrid[0:h, 0:w]
    hue = F(cycles) * ((xx + yy) / F(w + h)).astype(F) + np.arctan2(gy, gx).astype(F) * F(1 / (8 * math.pi))
    hue = (hue - np.floor(hue)).astype(F)
    k = np.stack([np.fmod(F(n) + F(6) * hue, F(6)) for n in (5, 3, 1)], -1)
    col = F(1) - np.clip(np.minimum(k, F(4) - k), 0, 1)
    return (e[..., None] * (F(0.8) * col + F(0.2))).astype(F)


def neon(img: np.ndarray, p: dict) -> np.ndarray:
    bg = p["background"]
    if p.get("style", "arcoiris") == "arcoiris":
        edges = neon_rainbow_edges(img, p["intensity"], NEON_THRESHOLD, NEON_CYCLES)
        bg = 0.5 * bg
    else:
        edges = sobel_rgb(img, p["intensity"])
    glow = correlate_f(edges, mask_gaussian(p["glow"]))
    return (F(bg) * img.astype(F) + edges + F(p["glow_strength"]) * glow).astype(F)


def oleo(img: np.ndarray, p: dict) -> np.ndarray:
    h, w = img.shape[:2]
    m = kuwahara(img, oleo_radius(p["radius"], w, h))
    L = (F(0.299) * m[..., 0] + F(0.587) * m[..., 1] + F(0.114) * m[..., 2])[..., None]
    return (L + F(p.get("saturation", 1.0)) * (m - L)).astype(F)


def kuwahara(img: np.ndarray, r: int) -> np.ndarray:
    h, w = img.shape[:2]
    a = img.astype(np.int64)
    pad = np.pad(a, ((r, r), (r, r), (0, 0)), mode="edge")
    n = (r + 1) ** 2
    best = None
    out = np.zeros(img.shape, F)
    # orden de cuadrantes igual al kernel: sup-izq, sup-der, inf-izq, inf-der
    for oy, ox in ((-r, -r), (-r, 0), (0, -r), (0, 0)):
        s = np.zeros((h, w, 3), np.int64)
        q = np.zeros((h, w, 3), np.int64)
        for dy in range(r + 1):
            for dx in range(r + 1):
                win = pad[r + oy + dy:r + oy + dy + h, r + ox + dx:r + ox + dx + w]
                s += win
                q += win * win
        var = (n * q - s * s).sum(axis=2)
        mean = (s.astype(F) / F(n)).astype(F)
        if best is None:
            best, out = var, mean
        else:
            m = var < best
            best = np.where(m, var, best)
            out = np.where(m[..., None], mean, out)
    return out.astype(F)


def aberration(img: np.ndarray, strength: float, vignette: float) -> np.ndarray:
    h, w = img.shape[:2]
    cx, cy = F(0.5) * F(w - 1), F(0.5) * F(h - 1)
    ys, xs = np.mgrid[0:h, 0:w].astype(F)
    dx, dy = xs - cx, ys - cy
    rmax = np.sqrt(cx * cx + cy * cy)
    v = F(1) - F(vignette) * (dx * dx + dy * dy) / (rmax * rmax)
    k = F(strength)
    a = img.astype(F)

    def samp(fx, fy, c):
        x0 = np.floor(fx).astype(int); y0 = np.floor(fy).astype(int)
        ax = fx - x0; ay = fy - y0
        xa, xb = np.clip(x0, 0, w - 1), np.clip(x0 + 1, 0, w - 1)
        ya, yb = np.clip(y0, 0, h - 1), np.clip(y0 + 1, 0, h - 1)
        ch = a[..., c]
        return (1 - ay) * ((1 - ax) * ch[ya, xa] + ax * ch[ya, xb]) + ay * ((1 - ax) * ch[yb, xa] + ax * ch[yb, xb])

    r = samp(xs + k * dx, ys + k * dy, 0)
    b = samp(xs - k * dx, ys - k * dy, 2)
    return np.stack([r * v, a[..., 1] * v, b * v], axis=-1).astype(F)


def _bilinear(logo: np.ndarray, u: np.ndarray, v: np.ndarray) -> np.ndarray:
    lh, lw = logo.shape[:2]
    u0 = np.floor(u).astype(int)
    v0 = np.floor(v).astype(int)
    fu = (u - u0)[..., None]
    fv = (v - v0)[..., None]
    L = logo.astype(F)

    def t(x, y):
        return L[np.clip(y, 0, lh - 1), np.clip(x, 0, lw - 1)]

    return ((1 - fv) * ((1 - fu) * t(u0, v0) + fu * t(u0 + 1, v0)) +
            fv * ((1 - fu) * t(u0, v0 + 1) + fu * t(u0 + 1, v0 + 1)))


def ups(img: np.ndarray, logo: np.ndarray | None, params: dict,
        blue=(0, 58, 112), yellow=(253, 185, 19)) -> tuple[np.ndarray, dict]:
    h, w = img.shape[:2]
    lw, lh = (logo.shape[1], logo.shape[0]) if logo is not None else (0, 0)
    lay = ups_layout(w, h, lw, lh, params)
    a = img.astype(F)
    c1, c2 = np.array(blue, F), np.array(yellow, F)
    t = (F(0.299) * a[..., 0] + F(0.587) * a[..., 1] + F(0.114) * a[..., 2]) / F(255)
    duo = (1 - t)[..., None] * c1 + t[..., None] * c2
    it = F(params["intensity"])
    m = (1 - it) * a + it * duo
    if lay["band_h"] > 0:
        ba = F(lay["band_alpha"])
        m[h - lay["band_h"]:] = (1 - ba) * m[h - lay["band_h"]:] + ba * c1
    if logo is not None and lw > 0:
        bx, by, bw, bh = lay["box_x"], lay["box_y"], lay["box_w"], lay["box_h"]
        ys, xs = np.mgrid[by:by + bh, bx:bx + bw]
        ys, xs = ys[ys[:, 0] < h], xs[ys[:, 0] < h]
        u = ((xs - bx) + 0.5) * lw / bw - 0.5
        v = ((ys - by) + 0.5) * lh / bh - 0.5
        s = _bilinear(logo, u.astype(F), v.astype(F))
        al = (s[..., 3:4] / F(255)) * F(params["logo_opacity"])
        region = m[ys, xs]
        m[ys, xs] = al * s[..., :3] + (1 - al) * region
    return m.astype(F), lay


def finalize(raw: np.ndarray, scale=1.0, offset=0.0, use_abs=False) -> np.ndarray:
    v = np.abs(raw) if use_abs else raw
    v = v.astype(F) * F(scale) + F(offset)
    return np.clip(np.rint(v), 0, 255).astype(np.uint8)


def run(filter_id: str, img: np.ndarray, params: dict, logo: np.ndarray | None = None):
    """Devuelve (crudo_float32, uint8) con la misma semántica del motor GPU."""
    if filter_id == "media":
        raw = correlate(img, mask_mean(params["kernel_size"]))
        return raw, finalize(raw)
    if filter_id == "nitidez":
        raw = correlate(img, mask_sharpen(params["amount"]))
        return raw, finalize(raw)
    if filter_id == "laplaciano":
        raw = correlate(img, mask_laplacian(params["variant"]))
        if params["mode"] == "color":
            raw = (F(params["background"]) * img.astype(F) + np.abs(raw)).astype(F)
            return raw, finalize(raw)
        if params["mode"] == "abs":
            return raw, finalize(raw, use_abs=True)
        return raw, finalize(raw, offset=128.0)
    if filter_id == "neon":
        raw = neon(img, params)
        return raw, finalize(raw)
    if filter_id == "oleo":
        raw = oleo(img, params)
        return raw, finalize(raw)
    if filter_id == "aberracion":
        raw = aberration(img, params["strength"], params["vignette"])
        return raw, finalize(raw)
    if filter_id == "sobel":
        if params["mode"] == "color":
            g = sobel_color(img, F(0.5) * F(params["scale"]))
            raw = (F(params["background"]) * img.astype(F) + g).astype(F)
            return raw, finalize(raw)
        raw = sobel_color(img, params["scale"])
        return raw, finalize(raw)
    if filter_id == "relieve":
        raw = emboss_color(img, params["strength"])
        return raw, finalize(raw)
    if filter_id == "ups":
        raw, _ = ups(img, logo, params)
        return raw, finalize(raw)
    raise ValueError(filter_id)


def total_threads(launches: list[dict]) -> int:
    return sum(math.prod(r["block"]) * math.prod(r["grid"]) for r in launches)
