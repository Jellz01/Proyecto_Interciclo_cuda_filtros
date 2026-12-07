"""Pruebas del adaptador POST /process (contrato del backend WebFlux), sin GPU.

Verifican que los códigos de filtro de Supabase se traducen a los filtros
propios con los parámetros correctos, que el resultado y las métricas vuelven
en el formato del contrato y que los errores usan sus códigos y estados HTTP.
"""
import base64
import io
import json
import threading
import time

import numpy as np
import pytest
from PIL import Image

from app.contract import CONTRACT_FILTERS, resolve_filter
from app.filters import FILTERS, validate_params
from tests import reference as ref
from tests.conftest import NoGpuEngine, png_bytes, sample_image


def post(client, img_bytes, filt, params=None, request_id="req-1", user_id="u1", field="file"):
    data = {"filter": filt, "params": json.dumps(params or {}), "request_id": request_id,
            "user_id": user_id, field: (io.BytesIO(img_bytes), "original.png")}
    return client.post("/process", data=data, content_type="multipart/form-data")


@pytest.mark.parametrize("filt,params", [
    ("mean", {"kernel_size": 5}), ("sharpen", {"strength": 2.0}), ("laplacian", {"neighbors": 8}),
    ("sobel", {"scale": 1.0}), ("emboss", {"strength": 1.5}),
    ("ups_brand", {"intensity": 0.8, "logo_opacity": 0.6, "logo_position": "top_left"}),
    ("neon", {"intensity": 1.5}), ("oleo", {"radius": 3}), ("aberracion", {"strength": 0.02}),
])
def test_todos_los_filtros_del_contrato(make_client, fake_engine, filt, params):
    c, _ = make_client(fake_engine)
    img = sample_image(37, 23, seed=1)
    r = post(c, png_bytes(img), filt, params, request_id="abc-123")
    assert r.status_code == 200, r.get_json()
    b = r.get_json()
    assert b["status"] == "COMPLETED" and b["request_id"] == "abc-123" and b["filter"] == filt
    assert (b["width"], b["height"]) == (37, 23)
    assert b["block"] == [16, 16, 1] and b["grid"] == [3, 2, 1]
    assert b["threads_total"] > 0 and b["gpu_time_ms"] > 0 and b["gpu_name"]

    out = np.asarray(Image.open(io.BytesIO(base64.b64decode(b["result_png_base64"]))).convert("RGB"))
    internal, conv = resolve_filter(filt)
    p = validate_params(FILTERS[internal], conv(params))
    _, exp = ref.run(internal, img, p, logo=None)
    assert np.array_equal(out, exp)


def test_mapeo_de_parametros():
    assert CONTRACT_FILTERS["sharpen"][1]({"strength": 2.0}) == {"amount": 2.0}
    assert CONTRACT_FILTERS["laplacian"][1]({"neighbors": 4}) == {"mode": "color", "variant": "4"}
    assert CONTRACT_FILTERS["laplacian"][1]({}) == {"mode": "color", "variant": "8"}
    assert CONTRACT_FILTERS["ups_brand"][1]({}) == {"intensity": 0.8, "logo_opacity": 0.6,
                                                    "logo_position": "bottom_right"}


def test_errores_de_entrada(make_client, fake_engine):
    c, _ = make_client(fake_engine)
    ok = png_bytes(sample_image(32, 32))
    casos = [
        (ok, "blur", {}, "req-1", 400, "UNKNOWN_FILTER"),
        (ok, "mean", {"kernel_size": 4}, "req-1", 400, "INVALID_PARAMS"),
        (b"esto no es una imagen", "mean", {}, "req-1", 422, "CORRUPT_IMAGE"),
        (png_bytes(np.zeros((4, 4, 3), np.uint8)), "mean", {}, "req-1", 422, "IMAGE_DIMENSIONS_EXCEEDED"),
        (ok, "mean", {}, "", 400, "INVALID_PARAMS"),
    ]
    for data, filt, params, rid, http, code in casos:
        r = post(c, data, filt, params, request_id=rid)
        b = r.get_json()
        assert (r.status_code, b["error_code"], b["status"]) == (http, code, "FAILED"), (filt, b)
        if rid:
            assert b["request_id"] == rid
    assert post(c, ok, "mean").status_code == 200  # el servicio sigue activo


def test_cola_llena_503(make_client, fake_engine):
    fake_engine.gate = threading.Event()  # bloquea el worker
    c, _ = make_client(fake_engine, queue_max=1)
    img = png_bytes(sample_image(32, 32))
    hilos = [threading.Thread(target=post, args=(c, img, "mean"), kwargs={"request_id": f"r{i}"})
             for i in range(2)]
    for t in hilos:
        t.start()
    time.sleep(0.5)  # r0 en proceso (bloqueado), r1 ocupa la cola
    r = post(c, img, "mean", request_id="r3")
    b = r.get_json()
    assert r.status_code == 503 and b["error_code"] == "QUEUE_FULL" and b["status"] == "REJECTED"
    assert b["request_id"] == "r3"
    fake_engine.gate.set()
    for t in hilos:
        t.join(timeout=10)


def test_sin_gpu_503(make_client):
    c, _ = make_client(NoGpuEngine)
    r = post(c, png_bytes(sample_image(32, 32)), "mean")
    assert r.status_code == 503 and r.get_json()["error_code"] == "GPU_UNAVAILABLE"


def test_campo_image_alternativo(make_client, fake_engine):
    c, _ = make_client(fake_engine)
    assert post(c, png_bytes(sample_image(32, 32)), "mean", field="image").status_code == 200
