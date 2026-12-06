import io
import sys
import threading
from pathlib import Path

import numpy as np
import pytest
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.errors import GpuProcessingError, GpuUnavailableError  # noqa: E402
from tests import reference as ref  # noqa: E402


def png_bytes(arr: np.ndarray, fmt: str = "PNG") -> bytes:
    buf = io.BytesIO()
    Image.fromarray(arr).save(buf, fmt)
    return buf.getvalue()


def sample_image(w=64, h=48, seed=0) -> np.ndarray:
    rng = np.random.default_rng(seed)
    return rng.integers(0, 256, (h, w, 3), dtype=np.uint8)


class FakeEngine:
    """DOBLE DE PRUEBA (solo tests de la API, sin GPU).

    Imita la interfaz de GpuEngine usando el oráculo NumPy para poder probar
    cola, estados, aislamiento y errores en máquinas sin GPU. El servicio real
    nunca lo usa: create_app() instancia GpuEngine por defecto.
    """
    gate: threading.Event | None = None
    fail_next: list = []
    instances = 0

    def __init__(self, cfg, log=None):
        type(self).instances += 1
        self.cfg = cfg

    def info(self):
        return {"name": "FakeGPU (tests)", "compute_capability": "0.0"}

    def run(self, spec, img, params, task_id="-", return_raw=False):
        if type(self).gate is not None:
            type(self).gate.wait(5)
        if type(self).fail_next:
            raise type(self).fail_next.pop(0)
        raw, out = ref.run(spec.id, img, params, logo=None)
        h, w = img.shape[:2]
        launches = [{"kernel": "fake", "block": [16, 16, 1],
                     "grid": [-(-w // 16), -(-h // 16), 1], "threads": 0}]
        launches[0]["threads"] = ref.total_threads(launches)
        m = {"filter": spec.id, "width": w, "height": h, "block_dim": [16, 16, 1],
             "grid_dim": launches[0]["grid"], "threads_launched": launches[0]["threads"],
             "kernel_launches": launches, "gpu_time_ms": 0.1, "h2d_ms": 0.01, "d2h_ms": 0.01,
             "timing_method": "fake"}
        return out, raw if return_raw else None, m

    def close(self):
        pass


class NoGpuEngine:
    def __init__(self, cfg, log=None):
        raise GpuUnavailableError("El driver CUDA no reporta ninguna GPU NVIDIA.")


@pytest.fixture
def fake_engine():
    FakeEngine.gate = None
    FakeEngine.fail_next = []
    FakeEngine.instances = 0
    return FakeEngine


@pytest.fixture
def make_client(tmp_path):
    apps = []

    def _make(engine=FakeEngine, **overrides):
        from app.api import create_app
        from app.config import Config
        # internal_token="" por defecto: el contenedor define INTERNAL_TOKEN en el entorno
        cfg = Config(data_dir=tmp_path / "data", log_dir=tmp_path / "logs", **{"internal_token": "", **overrides})
        app = create_app(cfg, engine_factory=engine)
        tm = app.extensions["task_manager"]
        tm.ready.wait(5)
        apps.append(tm)
        return app.test_client(), tm

    yield _make
    for tm in apps:
        if FakeEngine.gate is not None:
            FakeEngine.gate.set()
        tm.stop()


__all__ = ["png_bytes", "sample_image", "FakeEngine", "NoGpuEngine", "GpuProcessingError"]
