"""Pruebas de los KERNELS REALES en GPU (requieren NVIDIA + PyCUDA).

Comparan los valores crudos float32 (antes del recorte) de cada kernel con el
oráculo NumPy ya validado a mano en test_reference.py, con entradas pequeñas
de resultado conocido y con imágenes de tamaño no múltiplo del bloque (para
probar los límites de acceso del grid).

En una máquina sin GPU estas pruebas se OMITEN con el motivo exacto; no hay
respaldo en CPU.
    pytest -v tests/test_kernels_gpu.py
"""
import numpy as np
import pytest
from PIL import Image

from app.config import Config
from app.errors import GpuUnavailableError
from app.filters import FILTERS, validate_params
from tests import reference as ref
from tests.conftest import sample_image

try:
    from app.gpu_engine import GpuEngine
    _ENGINE = GpuEngine(Config())
    _SKIP = None
except GpuUnavailableError as exc:  # sin PyCUDA/driver/GPU
    _ENGINE, _SKIP = None, exc.message

pytestmark = pytest.mark.skipif(_ENGINE is None, reason=f"GPU no disponible: {_SKIP}")


@pytest.fixture(scope="module")
def eng():
    yield _ENGINE
    _ENGINE.close()  # libera el contexto CUDA (evita el aborto de PyCUDA al salir)


@pytest.fixture(scope="module")
def logo():
    with Image.open(Config().logo_path) as im:
        return np.asarray(im.convert("RGBA"), dtype=np.uint8)


def run(eng, fid, img, params=None):
    spec = FILTERS[fid]
    p = validate_params(spec, params or {})
    out, raw, m = eng.run(spec, img, p, task_id="pytest", return_raw=True)
    return p, out, raw, m


def rgb(g):
    return np.repeat(np.asarray(g, np.uint8)[..., None], 3, axis=2)


# ---------------------------------------------------- resultados conocidos
def test_media_impulso(eng):
    img = np.zeros((5, 5), np.uint8); img[2, 2] = 90
    _, out, raw, _ = run(eng, "media", rgb(img), {"kernel_size": 3})
    assert np.allclose(raw[1:4, 1:4], 10.0, atol=1e-4)
    assert out[2, 2, 0] == 10


def test_nitidez_valores_antes_del_recorte(eng):
    img = np.zeros((5, 5), np.uint8); img[2, 2] = 200
    _, out, raw, _ = run(eng, "nitidez", rgb(img), {"amount": 1.0})
    assert np.isclose(raw[2, 2, 0], 1000.0) and np.isclose(raw[2, 1, 0], -200.0)
    assert out[2, 2, 0] == 255 and out[2, 1, 0] == 0


def test_laplaciano_color_escalon(eng):
    img = np.zeros((5, 6, 3), np.uint8); img[:, 3:] = [100, 0, 50]
    _, out, raw, _ = run(eng, "laplaciano", img, {"variant": "4", "mode": "offset"})
    assert np.allclose(raw[2, 2], [100, 0, 50]) and np.allclose(raw[2, 3], [-100, 0, -50])
    assert list(out[2, 2]) == [228, 128, 178] and list(out[2, 3]) == [28, 128, 78]


def test_laplaciano_modo_color_sobre_la_foto(eng):
    # Modo color: background*C + |lap|. Escalón 0 -> (100, 0, 50) con background 0.5:
    #   col 2 (C=0,   lap=+100,0,+50)  -> [100, 0, 50]
    #   col 3 (C=100,0,50, lap=-100,0,-50) -> [50+100, 0, 25+50] = [150, 0, 75]
    #   col 5 (zona plana, lap=0)       -> 0.5*C = [50, 0, 25]  (la foto se ve, a color)
    img = np.zeros((5, 6, 3), np.uint8); img[:, 3:] = [100, 0, 50]
    _, out, raw, m = run(eng, "laplaciano", img, {"variant": "4", "mode": "color", "background": 0.5})
    assert np.allclose(raw[2, 2], [100, 0, 50]) and np.allclose(raw[2, 3], [150, 0, 75])
    assert list(out[2, 5]) == [50, 0, 25] and list(out[2, 0]) == [0, 0, 0]
    assert [k["kernel"] for k in m["kernel_launches"]] == ["conv2d", "edges_over_image", "finalize_u8"]


def test_neon_escalon(eng):
    img = np.zeros((5, 8, 3), np.uint8); img[:, 4:] = [255, 0, 255]
    _, _, raw, _ = run(eng, "neon", img, {"style": "original", "intensity": 1.0, "glow": 1,
                                          "glow_strength": 0.0, "background": 0.0})
    assert np.allclose(raw[2, 3], [255, 0, 255], atol=1e-3) and np.allclose(raw[2, 0], 0)


def test_neon_arcoiris_colorea_bordes_grises(eng):
    # escalón GRIS: el estilo original daría bordes grises; el arcoíris les da color saturado
    img = np.zeros((9, 40, 3), np.uint8); img[:, 20:] = 200
    _, _, raw, m = run(eng, "neon", img, {"glow": 1, "glow_strength": 0.0, "background": 0.0})
    edge = raw[4, 19]
    assert edge.max() > 200 and edge.max() - edge.min() > 100       # brillante y de color
    assert np.allclose(raw[4, 5], 0) and np.allclose(raw[4, 35], 0)  # sin bordes -> negro
    assert [k["kernel"] for k in m["kernel_launches"]][0] == "neon_rainbow_edges"


def test_oleo_conserva_bordes(eng):
    img = np.zeros((7, 8, 3), np.uint8); img[:, 4:] = 200
    _, _, raw, _ = run(eng, "oleo", img, {"radius": 2})
    assert np.allclose(raw[3, 3], 0) and np.allclose(raw[3, 4], 200)


def test_oleo_radio_escala_con_la_resolucion(eng):
    _, _, _, m = run(eng, "oleo", sample_image(1440, 720, seed=3), {"radius": 4})
    assert m["oleo_radius_effective"] == 8


def test_aberracion_desplazamiento(eng):
    img = np.zeros((5, 21, 3), np.uint8)
    img[..., 0] = img[..., 2] = np.arange(21, dtype=np.uint8) * 10
    _, _, raw, _ = run(eng, "aberracion", img, {"strength": 0.05, "vignette": 0.0})
    assert np.isclose(raw[2, 15, 0], 152.5, atol=1e-2) and np.isclose(raw[2, 15, 2], 147.5, atol=1e-2)


def test_sobel_escalon_gris(eng):
    # Escalón vertical 0 -> 100 en gris: |Gx| = 4*100 en las dos columnas del borde, 0 lejos.
    img = np.zeros((5, 8), np.uint8); img[:, 4:] = 100
    _, out, raw, _ = run(eng, "sobel", rgb(img), {"scale": 0.5, "mode": "edges"})
    assert np.allclose(raw[2, 3], 200.0, atol=1e-2) and np.allclose(raw[2, 4], 200.0, atol=1e-2)
    assert np.allclose(raw[2, 0], 0.0) and list(out[2, 3]) == [200, 200, 200]


def test_sobel_escalon_color(eng):
    # Escalón 0 -> (100, 0, 50): cada canal tiene su propio borde -> bordes DE COLOR.
    img = np.zeros((5, 8, 3), np.uint8); img[:, 4:] = [100, 0, 50]
    _, out, raw, _ = run(eng, "sobel", img, {"scale": 0.5, "mode": "edges"})
    assert np.allclose(raw[2, 3], [200.0, 0.0, 100.0], atol=1e-2)
    assert list(out[2, 3]) == [200, 0, 100] and list(out[2, 0]) == [0, 0, 0]


def test_sobel_modo_color_sobre_la_foto(eng):
    # Modo color: background*C + 0.5*scale*G. Escalón 0 -> (100,0,50), scale 1, background 0.5:
    #   G en las columnas 3 y 4 = 4*(100,0,50) = (400,0,200) -> 0.5*G = (200,0,100)
    #   col 3 (C=0)          -> [200, 0, 100]
    #   col 4 (C=100,0,50)   -> [50+200, 0, 25+100] = [250, 0, 125]
    #   col 7 (zona plana)   -> 0.5*C = [50, 0, 25]  (la foto se ve, a color)
    img = np.zeros((5, 8, 3), np.uint8); img[:, 4:] = [100, 0, 50]
    _, out, raw, m = run(eng, "sobel", img, {"scale": 1.0, "mode": "color", "background": 0.5})
    assert np.allclose(raw[2, 3], [200, 0, 100], atol=1e-2) and np.allclose(raw[2, 4], [250, 0, 125], atol=1e-2)
    assert list(out[2, 7]) == [50, 0, 25] and list(out[2, 0]) == [0, 0, 0]
    assert [k["kernel"] for k in m["kernel_launches"]] == ["sobel_rgb", "edges_over_image", "finalize_u8"]


def test_relieve_plano_y_escalon(eng):
    # Zona plana: la derivada direccional es 0 -> conserva el valor original (sin +128).
    img = np.full((5, 6), 10, np.uint8); img[:, 3:] = 60
    _, out, raw, _ = run(eng, "relieve", rgb(img), {"strength": 1.0})
    assert np.allclose(raw[2, 0], 10.0, atol=1e-3) and out[2, 0, 0] == 10
    # Columna 2 (antes del escalón): 10 + (-2*10 -10 -10 +60 +10 +2*60) = 10 + 150 = 160
    assert np.allclose(raw[2, 2], 160.0, atol=1e-3) and out[2, 2, 0] == 160
    # strength = 2 duplica solo la derivada: 10 + 2*150 = 310 -> recorte a 255
    _, out2, raw2, _ = run(eng, "relieve", rgb(img), {"strength": 2.0})
    assert np.allclose(raw2[2, 2], 310.0, atol=1e-3) and out2[2, 2, 0] == 255


def test_relieve_conserva_color(eng):
    # Zona plana de color: el relieve devuelve EXACTAMENTE el color original (no gris).
    img = np.zeros((6, 6, 3), np.uint8); img[:] = [200, 40, 90]
    _, out, raw, _ = run(eng, "relieve", img, {"strength": 1.5})
    assert np.allclose(raw, [200.0, 40.0, 90.0], atol=1e-3)
    assert (out == np.array([200, 40, 90], np.uint8)).all()


@pytest.mark.parametrize("pos", ["bottom_right", "bottom_left", "top_right", "top_left", "center"])
def test_ups_posiciones_logo(eng, logo, pos):
    img = sample_image(200, 120, seed=3)
    p, _, raw, m = run(eng, "ups", img, {"logo_position": pos, "logo_opacity": 1.0})
    lay = m["ups_layout"]
    exp, _ = ref.ups(img, logo, p)
    assert np.abs(raw - exp).max() <= 1e-2
    cx = lay["box_x"] + lay["box_w"] / 2
    cy = lay["box_y"] + lay["box_h"] / 2
    if pos.endswith("_left"):
        assert cx < 100
    if pos.endswith("_right"):
        assert cx > 100
    if pos.startswith("top_"):
        assert cy < 60
    if pos.startswith("bottom_"):
        assert cy > 60


def test_ups_region_y_mezcla(eng, logo):
    img = np.full((120, 200, 3), 255, np.uint8)
    p, out, raw, m = run(eng, "ups", img, {"intensity": 1.0, "logo_opacity": 1.0})
    lay = m["ups_layout"]
    assert np.allclose(raw[0, 0], [253, 185, 19], atol=0.05)          # fuera: duotono
    y = 120 - lay["band_h"]
    assert np.allclose(raw[y, 0], 0.25 * np.array([253, 185, 19]) + 0.75 * np.array([0, 58, 112]), atol=0.05)
    exp, _ = ref.ups(img, logo, p)
    bx, by, bw, bh = lay["box_x"], lay["box_y"], lay["box_w"], lay["box_h"]
    assert np.allclose(raw[by:by + bh, bx:bx + bw], exp[by:by + bh, bx:bx + bw], atol=0.05)  # región logo


# ------------------------------------- todos los filtros vs oráculo
@pytest.mark.parametrize("w,h", [(64, 48), (37, 23), (257, 131)])  # incluye tamaños no múltiplos de 16
@pytest.mark.parametrize("fid,params", [
    ("media", {"kernel_size": 3}), ("media", {"kernel_size": 31}),
    ("nitidez", {"amount": 2.5}),
    ("laplaciano", {"variant": "4", "mode": "abs"}), ("laplaciano", {"variant": "8", "mode": "offset"}),
    ("laplaciano", {"variant": "8"}), ("laplaciano", {"variant": "4", "background": 0.3}),
    ("neon", {}), ("neon", {"glow": 10, "intensity": 3.0}), ("neon", {"style": "original"}),
    ("oleo", {"radius": 2}), ("oleo", {"radius": 8}), ("oleo", {"radius": 3, "saturation": 2.0}),
    ("aberracion", {}), ("aberracion", {"strength": 0.05, "vignette": 1.0}),
    ("ups", {"intensity": 0.6, "logo_opacity": 0.8, "logo_scale": 0.3, "band": True}),
    ("ups", {"band": False}),
    ("sobel", {}), ("sobel", {"scale": 0.25}), ("sobel", {"mode": "edges", "scale": 2.0}),
    ("relieve", {}), ("relieve", {"strength": 3.0}),
])
def test_kernel_vs_oraculo(eng, logo, fid, params, w, h):
    img = sample_image(w, h, seed=w + h)
    p, out, raw, m = run(eng, fid, img, params)
    exp_raw, exp_out = ref.run(fid, img, p, logo=logo)
    assert raw.shape == exp_raw.shape
    diff = np.abs(raw - exp_raw)
    # Todos los filtros son ahora a color y sin pasos de redondeo intermedios:
    # solo difieren por FMA/orden de operaciones en float32.
    # sobel/relieve: por canal, magnitudes de hasta ~1400 (sqrt/FMA en GPU).
    tol = 2e-2 if fid in ("neon", "aberracion") else 5e-2 if fid in ("sobel", "relieve") else 1e-2
    assert diff.max() <= tol
    assert np.abs(out.astype(int) - exp_out.astype(int)).max() <= 1

    # Métricas: hilos = suma de bloque*grid de cada lanzamiento
    assert m["threads_launched"] == ref.total_threads(m["kernel_launches"])
    assert m["width"] == w and m["height"] == h and m["gpu_time_ms"] > 0
    bx, by, _ = m["block_dim"]
    assert m["grid_dim"][:2] == [-(-w // bx), -(-h // by)]
    assert m["threads_launched"] >= w * h  # cubre todos los píxeles


def test_imagen_grande_y_memoria_liberada(eng):
    import pycuda.driver as cuda
    free0, _ = cuda.mem_get_info()
    img = sample_image(2048, 1536, seed=9)
    for fid in ("media", "neon", "oleo", "ups"):
        _, out, _, m = run(eng, fid, img)
        assert out.shape[:2] == (1536, 2048) and m["gpu_time_ms"] > 0
    free1, _ = cuda.mem_get_info()
    assert abs(free1 - free0) < 64 * 2**20  # sin fugas significativas


def test_info(eng):
    info = eng.info()
    assert info["name"] and info["ups_logo_loaded"] is True
