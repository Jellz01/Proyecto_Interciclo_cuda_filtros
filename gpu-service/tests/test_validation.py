"""Entradas inválidas: formato real, tamaño, dimensiones, filtros y parámetros."""
import numpy as np
import pytest

from app.config import Config
from app.errors import ServiceError
from app.filters import FILTERS, get_filter, validate_params
from app.validation import check_upload, decode_rgb
from tests.conftest import png_bytes, sample_image

CFG = Config(max_upload_mb=1, max_width=256, max_height=256, max_pixels=256 * 256)


def code(fn, *a):
    with pytest.raises(ServiceError) as e:
        fn(*a)
    return e.value.code, e.value.http_status


def test_catalogo_de_filtros():
    assert list(FILTERS) == ["media", "nitidez", "laplaciano", "neon", "oleo", "aberracion", "sobel", "relieve", "ups"]
    assert all(f.output == "rgb" for f in FILTERS.values())   # todos a color


def test_archivo_no_imagen_con_extension_falsa():
    assert code(check_upload, b"esto no es un jpg" * 10, CFG) == ("INVALID_IMAGE", 400)


def test_archivo_vacio_y_truncado():
    assert code(check_upload, b"", CFG)[0] == "EMPTY_FILE"
    data = png_bytes(sample_image())
    with pytest.raises(ServiceError):
        check_upload(data[: len(data) // 2], CFG)
        decode_rgb(data[: len(data) // 2], CFG)


def test_formato_no_soportado():
    from PIL import Image
    import io
    buf = io.BytesIO(); Image.fromarray(sample_image()).save(buf, "GIF")
    assert code(check_upload, buf.getvalue(), CFG) == ("UNSUPPORTED_FORMAT", 415)


def test_dimensiones_excedidas_y_minimas():
    assert code(check_upload, png_bytes(np.zeros((300, 10, 3), np.uint8)), CFG)[0] == "IMAGE_TOO_LARGE"
    assert code(check_upload, png_bytes(np.zeros((4, 4, 3), np.uint8)), CFG)[0] == "IMAGE_TOO_SMALL"


def test_archivo_demasiado_pesado():
    big = np.random.default_rng(1).integers(0, 256, (250, 250, 3), dtype=np.uint8)
    cfg = Config(max_upload_mb=0.05)
    assert code(check_upload, png_bytes(big), cfg) == ("FILE_TOO_LARGE", 413)


def test_jpeg_valido():
    info = check_upload(png_bytes(sample_image(), "JPEG"), CFG)
    assert info == {"format": "JPEG", "width": 64, "height": 48}


def test_filtro_desconocido():
    assert code(get_filter, "blur3000") == ("UNKNOWN_FILTER", 400)
    assert code(get_filter, None)[0] == "MISSING_FILTER"


@pytest.mark.parametrize("fid,params", [
    ("media", {"kernel_size": 4}),          # par
    ("media", {"kernel_size": 33}),         # fuera de rango
    ("media", {"kernel_size": "abc"}),
    ("media", {"kernel_size": 3.5}),
    ("nitidez", {"amount": -1}),
    ("nitidez", {"amount": "nan"}),
    ("laplaciano", {"variant": "6"}),
    ("oleo", {"radius": 1}),
    ("neon", {"glow": 11}),
    ("aberracion", {"strength": 0.5}),
    ("ups", {"band": "quizas"}),
    ("oleo", {"otro": 1}),                  # parámetro no permitido
])
def test_parametros_invalidos(fid, params):
    assert code(validate_params, FILTERS[fid], params)[0] == "INVALID_PARAMS"


def test_parametros_por_defecto_y_coercion():
    assert validate_params(FILTERS["media"], {}) == {"kernel_size": 5}
    assert validate_params(FILTERS["media"], {"kernel_size": "7"}) == {"kernel_size": 7}
    assert validate_params(FILTERS["ups"], {"band": "false"})["band"] is False
