"""
Pruebas de valores conocidos (entradas pequeñas) — ejecutar EN EL SERVIDOR CON GPU:
  docker compose exec gpu-service python3 test_known_values.py
Compara la salida del kernel con el valor esperado calculado a mano.
"""
import numpy as np
from app import worker, Job

def run(f, p, img):
    j = Job("test", f, p, img); worker.q.put(j); out, m = j.future.result(timeout=30); return out, m

# 1) Media 3x3 sobre imagen constante 100 -> 100 en todos los píxeles (bordes clamp)
img = np.full((5, 5, 3), 100, np.uint8)
out, m = run("mean", {"kernel_size": 3}, img); assert (out == 100).all(), out[..., 0]
print("mean OK", m)
# 2) Media 3x3: impulso 90 en el centro de 5x5 -> centro 10 (90/9), vecinos 10, esquinas 0
img = np.zeros((5, 5, 3), np.uint8); img[2, 2] = 90
out, _ = run("mean", {"kernel_size": 3}, img); assert out[2, 2, 0] == 10 and out[1, 1, 0] == 10 and out[0, 0, 0] == 0
print("mean impulso OK")
# 3) Laplaciano 4 vecinos sobre impulso 50 -> centro |−200| = 200, vecino ortogonal 50, diagonal 0
img = np.zeros((5, 5, 3), np.uint8); img[2, 2] = 50
out, _ = run("laplacian", {"neighbors": 4}, img); assert out[2, 2, 0] == 200 and out[2, 1, 0] == 50 and out[1, 1, 0] == 0
print("laplacian OK")
# 4) Nitidez k=1 en imagen constante -> sin cambio (suma de coeficientes = 1)
img = np.full((4, 4, 3), 77, np.uint8)
out, _ = run("sharpen", {"strength": 1.0}, img); assert (out == 77).all()
print("sharpen OK")
# 5) Sobel en imagen constante -> 0 ; emboss en constante -> 128 (suma de máscara = 1 -> 77*1*1+128 = 205)
out, _ = run("sobel", {"scale": 1.0}, img); assert (out == 0).all()
out, _ = run("emboss", {"strength": 1.0}, img); assert (out == 205).all(), out[..., 0]
print("sobel/emboss OK")
# 6) UPS: imagen negra, intensity=1 -> azul UPS (0,60,113) fuera del marco; marco dorado (242,169,0)
img = np.zeros((100, 100, 3), np.uint8)
out, m = run("ups_brand", {"intensity": 1.0, "logo_opacity": 0.0, "logo_position": "center"}, img)
assert tuple(out[0, 0]) == (242, 169, 0) and tuple(out[10, 10]) == (0, 60, 113), (out[0, 0], out[10, 10])
assert m["kernel_launches"] == 2
print("ups_brand OK", m)
print("TODAS LAS PRUEBAS DE VALORES CONOCIDOS PASARON")
