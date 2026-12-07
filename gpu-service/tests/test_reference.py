"""Valida el oráculo NumPy con entradas pequeñas de resultado conocido (a mano).

Así, cuando las pruebas GPU comparan kernels vs oráculo, el oráculo ya está
verificado contra valores calculados manualmente.
"""
import numpy as np

from tests import reference as ref


def rgb(gray2d):
    return np.repeat(np.asarray(gray2d, np.uint8)[..., None], 3, axis=2)


def test_media_impulso_3x3():
    img = np.zeros((5, 5), np.uint8); img[2, 2] = 90
    raw, out = ref.run("media", rgb(img), {"kernel_size": 3})
    # Cada píxel de la vecindad 3x3 del impulso vale 90/9 = 10
    assert np.allclose(raw[1:4, 1:4, 0], 10.0)
    assert raw[0, 0, 0] == 0.0
    assert out[2, 2, 0] == 10


def test_media_borde_replicado():
    img = np.zeros((4, 4), np.uint8); img[0, 0] = 90
    raw, _ = ref.run("media", rgb(img), {"kernel_size": 3})
    # En la esquina, la réplica hace que (0,0) aparezca 4 veces en su vecindad
    assert np.isclose(raw[0, 0, 0], 4 * 90 / 9)


def test_nitidez_constante_no_cambia_y_valores_antes_de_recorte():
    img = np.full((6, 6), 100, np.uint8)
    raw, out = ref.run("nitidez", rgb(img), {"amount": 1.0})
    assert np.allclose(raw, 100.0) and (out == 100).all()
    img2 = np.zeros((5, 5), np.uint8); img2[2, 2] = 200
    raw2, out2 = ref.run("nitidez", rgb(img2), {"amount": 1.0})
    assert np.isclose(raw2[2, 2, 0], 1000.0)   # 5*200 antes del recorte
    assert np.isclose(raw2[2, 1, 0], -200.0)   # vecino: -200 antes del recorte
    assert out2[2, 2, 0] == 255 and out2[2, 1, 0] == 0


def test_laplaciano_color_constante_y_escalon_por_canal():
    raw, out = ref.run("laplaciano", np.full((5, 5, 3), 77, np.uint8), {"variant": "4", "mode": "abs"})
    assert np.allclose(raw, 0) and (out == 0).all()
    img = np.zeros((5, 6, 3), np.uint8); img[:, 3:] = [100, 0, 50]   # escalón solo en R y B
    raw, out = ref.run("laplaciano", img, {"variant": "4", "mode": "offset"})
    assert np.allclose(raw[2, 2], [100, 0, 50]) and np.allclose(raw[2, 3], [-100, 0, -50])
    assert list(out[2, 2]) == [228, 128, 178] and list(out[2, 3]) == [28, 128, 78]


def test_laplaciano_8_vecinos_impulso():
    img = np.zeros((5, 5, 3), np.uint8); img[2, 2] = [10, 20, 30]
    raw, _ = ref.run("laplaciano", img, {"variant": "8", "mode": "abs"})
    assert np.allclose(raw[2, 2], [-80, -160, -240]) and np.allclose(raw[1, 1], [10, 20, 30])


def test_neon_escalon_y_fondo():
    img = np.zeros((5, 8, 3), np.uint8); img[:, 4:] = [255, 0, 255]
    p = {"style": "original", "intensity": 1.0, "glow": 1, "glow_strength": 0.0, "background": 0.0}
    raw, _ = ref.run("neon", img, p)
    assert np.allclose(raw[2, 3], [255, 0, 255]) and np.allclose(raw[2, 4], [255, 0, 255])  # 1020/4
    assert np.allclose(raw[2, 0], 0) and np.allclose(raw[2, 7], 0)
    # fondo: imagen constante -> sin bordes, solo background * original
    raw2, _ = ref.run("neon", np.full((6, 6, 3), 200, np.uint8), {**p, "background": 0.25, "glow_strength": 1.0})
    assert np.allclose(raw2, 50.0)


def test_neon_brillo_se_extiende_fuera_del_borde():
    img = np.zeros((9, 16, 3), np.uint8); img[:, 8:] = 255
    p = {"style": "original", "intensity": 1.0, "glow": 3, "glow_strength": 1.0, "background": 0.0}
    raw, _ = ref.run("neon", img, p)
    assert raw[4, 5, 0] > 0          # a 2 px del borde ya no hay borde, pero sí brillo
    assert np.isclose(raw[4, 0, 0], 0, atol=1e-3)


def test_neon_arcoiris_tono_y_fondo():
    p = {"style": "arcoiris", "intensity": 1.5, "glow": 1, "glow_strength": 0.0, "background": 0.4}
    # imagen constante: sin bordes -> solo 0.5 * background * original
    raw, _ = ref.run("neon", np.full((6, 6, 3), 100, np.uint8), p)
    assert np.allclose(raw, 20.0)
    # mismo borde vertical en dos alturas distintas -> tonos distintos (el arcoíris avanza en x+y)
    img = np.zeros((60, 8, 3), np.uint8); img[:, 4:] = 255
    raw, _ = ref.run("neon", img, {**p, "background": 0.0})
    assert not np.allclose(raw[5, 3], raw[50, 3], atol=5)


def test_oleo_radio_y_saturacion():
    from app.filters import oleo_radius
    assert oleo_radius(4, 640, 480) == 4 and oleo_radius(4, 1440, 720) == 8
    assert oleo_radius(8, 4000, 3000) == 16                       # tope
    img = np.zeros((6, 6, 3), np.uint8); img[:] = [200, 100, 100]   # L = 129.9
    raw, _ = ref.run("oleo", img, {"radius": 2, "saturation": 2.0})
    assert np.allclose(raw[3, 3], [270.1, 70.1, 70.1], atol=1e-3)  # L + 2*(c - L)


def test_oleo_conserva_bordes_y_promedia_cuadrante():
    img = np.zeros((7, 8, 3), np.uint8); img[:, 4:] = 200
    raw, _ = ref.run("oleo", img, {"radius": 2})
    assert np.allclose(raw[3, 3], 0) and np.allclose(raw[3, 4], 200)   # el borde no se difumina
    # cuadrante de menor varianza: sup-izq plano (10); el resto tiene píxeles de ajedrez 0/250
    noisy = np.full((5, 5, 3), 10, np.uint8)
    yy, xx = np.mgrid[0:5, 0:5]
    m = (yy > 2) | (xx > 2)
    noisy[m] = (((yy + xx) % 2) * 250)[m][:, None]
    raw, _ = ref.run("oleo", noisy, {"radius": 2})
    assert np.allclose(raw[2, 2], 10)   # elige el cuadrante plano sup-izq (media 10)


def test_aberracion_identidad_centro_y_viñeta():
    img = np.random.default_rng(0).integers(0, 256, (9, 11, 3), dtype=np.uint8)
    raw, _ = ref.run("aberracion", img, {"strength": 0.0, "vignette": 0.0})
    assert np.allclose(raw, img)
    raw, _ = ref.run("aberracion", img, {"strength": 0.0, "vignette": 1.0})
    assert np.allclose(raw[4, 5], img[4, 5])          # centro: sin viñeta
    assert np.allclose(raw[0, 0], 0, atol=1e-3)       # esquina: rn=1 -> negro


def test_aberracion_desplaza_rojo_y_azul_en_sentidos_opuestos():
    h, w = 5, 21
    img = np.zeros((h, w, 3), np.uint8)
    img[..., 0] = img[..., 2] = np.arange(w, dtype=np.uint8) * 10   # rampa horizontal
    raw, _ = ref.run("aberracion", img, {"strength": 0.05, "vignette": 0.0})
    # fila central, x=15, cx=10: R se lee en x=15.25 (152.5), B en 14.75 (147.5)
    assert np.isclose(raw[2, 15, 0], 152.5, atol=1e-3) and np.isclose(raw[2, 15, 2], 147.5, atol=1e-3)


def test_ups_region_y_regla_de_mezcla():
    img = np.full((100, 200, 3), 255, np.uint8)  # blanco -> t=1 -> amarillo
    logo = np.zeros((10, 10, 4), np.uint8); logo[..., :3] = [255, 0, 0]; logo[..., 3] = 255
    p = {"intensity": 1.0, "logo_opacity": 1.0, "logo_scale": 0.2, "band": True}
    raw, lay = ref.ups(img, logo, p)
    # Fuera de franja y logo: duotono puro = amarillo UPS
    assert np.allclose(raw[0, 0], [253, 185, 19], atol=0.05)
    # Franja (fuera del logo): 0.25*amarillo + 0.75*azul
    y = 100 - lay["band_h"]
    assert np.allclose(raw[y, 0], 0.25 * np.array([253, 185, 19]) + 0.75 * np.array([0, 58, 112]), atol=0.05)
    # Centro del logo opaco: color del logo
    cy, cx = lay["box_y"] + lay["box_h"] // 2, lay["box_x"] + lay["box_w"] // 2
    assert np.allclose(raw[cy, cx], [255, 0, 0], atol=0.05)
    # Opacidad 0.5 -> mezcla 50/50 en el centro del logo
    raw2, _ = ref.ups(img, logo, {**p, "logo_opacity": 0.5})
    expect = 0.5 * np.array([255, 0, 0]) + 0.5 * raw[y + 0, 0]  # base = franja
    assert np.allclose(raw2[cy, cx], expect, atol=0.1)
