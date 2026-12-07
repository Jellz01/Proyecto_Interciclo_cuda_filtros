"""Pruebas del servicio REST sin GPU (usa el doble de prueba FakeEngine).

Cubren: ciclo de vida de la tarea, aislamiento entre usuarios, rechazo por
cola llena, errores de entrada, recuperación tras fallo y diagnóstico sin GPU.
Las pruebas que ejecutan los kernels reales están en test_kernels_gpu.py.
"""
import io
import threading
import time

import numpy as np
from PIL import Image

from app.errors import GpuProcessingError
from tests import reference as ref
from tests.conftest import NoGpuEngine, png_bytes, sample_image


def submit(client, img, user="u1", filt="media", params="{}", wait=False):
    q = "?wait=true" if wait else ""
    return client.post(f"/api/v1/process{q}", headers={"X-User-Id": user},
                       data={"filter": filt, "params": params,
                             "image": (io.BytesIO(png_bytes(img)), "x.png")},
                       content_type="multipart/form-data")


def wait_done(client, tid, user="u1", timeout=5):
    t0 = time.time()
    while time.time() - t0 < timeout:
        r = client.get(f"/api/v1/tasks/{tid}", headers={"X-User-Id": user})
        if r.json["status"] in ("completed", "failed", "rejected"):
            return r.json
        time.sleep(0.02)
    raise AssertionError("timeout")


def test_health_y_catalogo(make_client, fake_engine):
    c, _ = make_client(fake_engine)
    h = c.get("/health")
    assert h.status_code == 200 and h.json["status"] == "ok"
    f = c.get("/api/v1/filters").json["filters"]
    assert [x["id"] for x in f] == ["media", "nitidez", "laplaciano", "neon", "oleo", "aberracion", "sobel", "relieve", "ups"]


def test_flujo_async_y_resultado(make_client, fake_engine):
    c, _ = make_client(fake_engine)
    img = sample_image()
    r = submit(c, img, params='{"kernel_size": 3}')
    assert r.status_code == 202 and r.headers["Location"].endswith(r.json["task_id"])
    t = wait_done(c, r.json["task_id"])
    assert t["status"] == "completed" and t["user_id"] == "u1"
    m = t["metrics"]
    assert m["width"] == 64 and m["height"] == 48 and m["metrics_available"] is True
    assert m["threads_launched"] == 16 * 16 * 4 * 3
    png = c.get(t["result_url"], headers={"X-User-Id": "u1"})
    assert png.status_code == 200 and png.mimetype == "image/png"
    out = np.asarray(Image.open(io.BytesIO(png.data)))
    assert np.array_equal(out, ref.run("media", img, {"kernel_size": 3})[1])


def test_modo_sincrono(make_client, fake_engine):
    c, _ = make_client(fake_engine)
    r = submit(c, sample_image(), filt="laplaciano", params='{"variant":"8"}', wait=True)
    assert r.status_code == 200 and r.json["status"] == "completed"
    assert r.json["params"] == {"variant": "8", "mode": "color", "background": 0.7}


def test_aislamiento_entre_usuarios_concurrentes(make_client, fake_engine):
    c, _ = make_client(fake_engine)
    imgs = {"ana": sample_image(seed=1), "luis": sample_image(seed=2)}
    ids = {}

    def go(u):
        ids[u] = submit(c, imgs[u], user=u).json["task_id"]

    th = [threading.Thread(target=go, args=(u,)) for u in imgs]
    [t.start() for t in th]; [t.join() for t in th]
    for u, img in imgs.items():
        wait_done(c, ids[u], user=u)
        data = c.get(f"/api/v1/tasks/{ids[u]}/result", headers={"X-User-Id": u}).data
        assert np.array_equal(np.asarray(Image.open(io.BytesIO(data))), ref.run("media", img, {"kernel_size": 5})[1])
    # Un usuario no puede ver la tarea del otro (404, no revela existencia)
    assert c.get(f"/api/v1/tasks/{ids['ana']}", headers={"X-User-Id": "luis"}).status_code == 404
    assert c.get(f"/api/v1/tasks/{ids['ana']}/result", headers={"X-User-Id": "luis"}).status_code == 404
    assert c.get(f"/api/v1/tasks/{ids['ana']}").status_code == 400  # sin usuario


def test_cola_llena_rechazo_controlado(make_client, fake_engine):
    fake_engine.gate = threading.Event()  # bloquea el worker
    c, tm = make_client(fake_engine, queue_max=2)
    codes = [submit(c, sample_image()).status_code]
    t0 = time.time()
    while tm.current_task is None and time.time() - t0 < 2:  # el worker toma la 1.a
        time.sleep(0.01)
    codes += [submit(c, sample_image()).status_code for _ in range(4)]
    # 1 en proceso + 2 en cola = 3 aceptadas; el resto rechazadas
    assert codes.count(202) == 3 and codes.count(429) == 2
    r = submit(c, sample_image())
    assert r.status_code == 429 and r.headers["Retry-After"] == "2"
    assert r.json["error"]["code"] == "QUEUE_FULL"
    assert r.json["task"]["metrics"]["gpu_time_ms"] is None
    fake_engine.gate.set()
    # las aceptadas terminan bien tras liberar
    time.sleep(0.3)
    assert tm.counters["completed"] == 3 and tm.counters["rejected"] == 3


def test_entradas_invalidas_y_continuidad(make_client, fake_engine):
    c, _ = make_client(fake_engine)
    h = {"X-User-Id": "u1"}
    bad = c.post("/api/v1/process", headers=h, content_type="multipart/form-data",
                 data={"filter": "media", "image": (io.BytesIO(b"hola" * 50), "foto.jpg")})
    assert bad.status_code == 400 and bad.json["error"]["code"] == "INVALID_IMAGE"
    assert submit(c, sample_image(), filt="xyz").json["error"]["code"] == "UNKNOWN_FILTER"
    assert submit(c, sample_image(), params='{"kernel_size": 2}').json["error"]["code"] == "INVALID_PARAMS"
    assert submit(c, sample_image(), params='no-json').status_code == 400
    big = np.zeros((5000, 10, 3), np.uint8)
    assert submit(c, big).json["error"]["code"] == "IMAGE_TOO_LARGE"
    # el servicio sigue atendiendo
    assert submit(c, sample_image(), wait=True).status_code == 200


def test_recuperacion_tras_fallo_gpu(make_client, fake_engine):
    fake_engine.fail_next = [GpuProcessingError("GPU_KERNEL_ERROR", "fallo simulado", fatal=True)]
    c, tm = make_client(fake_engine)
    r1 = submit(c, sample_image(), wait=True)
    assert r1.status_code == 500 and r1.json["task"]["status"] == "failed"
    assert r1.json["task"]["metrics"]["metrics_available"] is False
    assert r1.json["task"]["metrics"]["gpu_time_ms"] is None
    assert fake_engine.instances == 2  # contexto recreado
    r2 = submit(c, sample_image(), wait=True)
    assert r2.status_code == 200 and r2.json["status"] == "completed"
    assert tm.counters["failed"] == 1 and tm.counters["completed"] == 1


def test_sin_gpu_diagnostico_claro(make_client):
    c, _ = make_client(NoGpuEngine)
    h = c.get("/health")
    assert h.status_code == 503 and h.json["status"] == "gpu_unavailable"
    assert "GPU" in h.json["error"]["message"]
    r = submit(c, sample_image())
    assert r.status_code == 503 and r.json["error"]["code"] == "GPU_UNAVAILABLE"


def test_token_interno(make_client, fake_engine):
    c, _ = make_client(fake_engine, internal_token="secreto")
    assert c.get("/api/v1/filters").status_code == 401
    assert c.get("/api/v1/filters", headers={"X-Internal-Token": "secreto"}).status_code == 200
    assert c.get("/health").status_code == 200


def test_limpieza_de_resultados(make_client, fake_engine):
    c, tm = make_client(fake_engine, result_ttl_s=0)
    tid = submit(c, sample_image(), wait=True).json["task_id"]
    assert (tm.results_dir / tid / "result.png").exists()
    assert tm.cleanup(now=time.time() + 1) == 1
    assert not (tm.results_dir / tid).exists()
    assert c.get(f"/api/v1/tasks/{tid}", headers={"X-User-Id": "u1"}).status_code == 404
