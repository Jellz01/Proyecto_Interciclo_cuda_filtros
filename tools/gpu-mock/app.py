"""
MOCK del servicio GPU — SOLO para desarrollo del backend/app en la Mac sin NVIDIA.
NO ejecuta CUDA: devuelve la imagen en escala de grises y marca gpu_name="MOCK-SIN-GPU",
con métricas GPU en null (no se inventan valores). No usar en la evaluación.
"""
import base64, io, json, time, uuid
from fastapi import FastAPI, File, Form, UploadFile
from fastapi.responses import JSONResponse
from PIL import Image

app = FastAPI(title="UPSGlam GPU MOCK")
FILTERS = {"mean", "sharpen", "laplacian", "sobel", "emboss", "ups_brand"}

@app.get("/health")
def health():
    return {"status": "UP", "gpu": "MOCK-SIN-GPU", "cuda": False, "mock": True}

@app.post("/process")
async def process(file: UploadFile = File(...), filter: str = Form(...), params: str = Form("{}"),
                  request_id: str = Form(...), user_id: str = Form("")):
    if filter not in FILTERS:
        return JSONResponse(status_code=400, content={"request_id": request_id, "status": "FAILED",
                            "error_code": "UNKNOWN_FILTER", "message": f"Filtro desconocido: {filter}"})
    data = await file.read()
    img = Image.open(io.BytesIO(data)).convert("L").convert("RGB")
    time.sleep(0.2)
    buf = io.BytesIO(); img.save(buf, format="PNG")
    return {"request_id": request_id, "task_id": str(uuid.uuid4()), "status": "COMPLETED", "filter": filter,
            "width": img.width, "height": img.height, "block": None, "grid": None, "threads_total": None,
            "kernel_launches": None, "gpu_time_ms": None, "gpu_name": "MOCK-SIN-GPU",
            "params": json.loads(params or "{}"), "result_png_base64": base64.b64encode(buf.getvalue()).decode()}
