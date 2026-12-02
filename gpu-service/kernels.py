"""
UPSGlam · Kernels propios CUDA C ejecutados con PyCUDA.

Representación: imagen RGB uint8 entrelazada (HxWx3, row-major). 1 hilo = 1 píxel (los 3 canales).
Bloque 16x16x1 (256 hilos). Grid = ceil(W/16) x ceil(H/16) x 1.
Límites: cada hilo verifica x < W && y < H (los hilos sobrantes del último bloque no escriben).
Bordes de convolución: "clamp" (replicación del píxel más cercano dentro de la imagen).
Tipos: acumulación en float32; resultado recortado a [0,255] y convertido a uint8.
Memoria: entrada/salida en memoria global (cuda.mem_alloc); máscara de convolución en
memoria constante (__constant__ c_mask, máx. 21x21). Transferencias: H2D de la imagen y la
máscara, D2H del resultado; el tiempo GPU se mide con eventos CUDA solo alrededor de los kernels.

Clasificación:
  CONVOLUCIÓN : mean, sharpen, laplacian, sobel (2 máscaras), emboss
  TRANSFORMACIÓN + COMPOSICIÓN : ups_brand (duotono UPS + marco + alpha blending del logotipo)
"""
import math

import numpy as np

CUDA_SRC = r"""
#define MAX_K 21
__constant__ float c_mask[MAX_K * MAX_K];

__device__ __forceinline__ int clampi(int v, int lo, int hi) { return v < lo ? lo : (v > hi ? hi : v); }
__device__ __forceinline__ unsigned char sat(float v) { return (unsigned char)(v < 0.f ? 0.f : (v > 255.f ? 255.f : v + 0.5f)); }
__device__ __forceinline__ float lum(const unsigned char* p) { return 0.299f * p[0] + 0.587f * p[1] + 0.114f * p[2]; }

// Convolución genérica KxK por canal (mean, sharpen, laplacian). absval=1 -> |suma| (laplaciano).
__global__ void conv_rgb(const unsigned char* in, unsigned char* out, int w, int h, int k, int absval)
{
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= w || y >= h) return;
    int r = k / 2;
    float acc0 = 0.f, acc1 = 0.f, acc2 = 0.f;
    for (int j = -r; j <= r; ++j) {
        int yy = clampi(y + j, 0, h - 1);
        for (int i = -r; i <= r; ++i) {
            int xx = clampi(x + i, 0, w - 1);
            float m = c_mask[(j + r) * k + (i + r)];
            const unsigned char* p = in + (yy * w + xx) * 3;
            acc0 += m * p[0]; acc1 += m * p[1]; acc2 += m * p[2];
        }
    }
    if (absval) { acc0 = fabsf(acc0); acc1 = fabsf(acc1); acc2 = fabsf(acc2); }
    unsigned char* o = out + (y * w + x) * 3;
    o[0] = sat(acc0); o[1] = sat(acc1); o[2] = sat(acc2);
}

// Sobel sobre luminancia: Gx=[-1 0 1;-2 0 2;-1 0 1], Gy=[-1 -2 -1;0 0 0;1 2 1]; |G|*scale
__global__ void sobel(const unsigned char* in, unsigned char* out, int w, int h, float scale)
{
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= w || y >= h) return;
    const int gx[9] = {-1, 0, 1, -2, 0, 2, -1, 0, 1};
    const int gy[9] = {-1, -2, -1, 0, 0, 0, 1, 2, 1};
    float sx = 0.f, sy = 0.f;
    for (int j = -1; j <= 1; ++j)
        for (int i = -1; i <= 1; ++i) {
            float l = lum(in + (clampi(y + j, 0, h - 1) * w + clampi(x + i, 0, w - 1)) * 3);
            sx += gx[(j + 1) * 3 + (i + 1)] * l;
            sy += gy[(j + 1) * 3 + (i + 1)] * l;
        }
    unsigned char v = sat(sqrtf(sx * sx + sy * sy) * scale);
    unsigned char* o = out + (y * w + x) * 3;
    o[0] = v; o[1] = v; o[2] = v;
}

// Relieve sobre luminancia: [-2 -1 0; -1 1 1; 0 1 2]*strength + 128
__global__ void emboss(const unsigned char* in, unsigned char* out, int w, int h, float strength)
{
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= w || y >= h) return;
    const float m[9] = {-2.f, -1.f, 0.f, -1.f, 1.f, 1.f, 0.f, 1.f, 2.f};
    float s = 0.f;
    for (int j = -1; j <= 1; ++j)
        for (int i = -1; i <= 1; ++i)
            s += m[(j + 1) * 3 + (i + 1)] * lum(in + (clampi(y + j, 0, h - 1) * w + clampi(x + i, 0, w - 1)) * 3);
    unsigned char v = sat(s * strength + 128.f);
    unsigned char* o = out + (y * w + x) * 3;
    o[0] = v; o[1] = v; o[2] = v;
}

// UPS (1/2) TRANSFORMACIÓN DE COLOR: duotono azul UPS (0,60,113) -> dorado UPS (242,169,0)
// según luminancia, mezclado con el original (intensity) + marco dorado de grosor 'border'.
__global__ void ups_duotone(const unsigned char* in, unsigned char* out, int w, int h, float intensity, int border)
{
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= w || y >= h) return;
    const unsigned char* p = in + (y * w + x) * 3;
    unsigned char* o = out + (y * w + x) * 3;
    if (x < border || y < border || x >= w - border || y >= h - border) {
        o[0] = 242; o[1] = 169; o[2] = 0; return;
    }
    float t = lum(p) / 255.f;
    float d0 = 0.f * (1.f - t) + 242.f * t;
    float d1 = 60.f * (1.f - t) + 169.f * t;
    float d2 = 113.f * (1.f - t) + 0.f * t;
    o[0] = sat(p[0] * (1.f - intensity) + d0 * intensity);
    o[1] = sat(p[1] * (1.f - intensity) + d1 * intensity);
    o[2] = sat(p[2] * (1.f - intensity) + d2 * intensity);
}

// UPS (2/2) COMPOSICIÓN: alpha blending del logotipo RGBA (lw x lh) en (ox, oy):
// out = out*(1-a) + logo*a, a = alpha_logo/255 * opacity. Solo hilos dentro del logo.
__global__ void ups_logo_blend(unsigned char* img, int w, int h, const unsigned char* logo,
                               int lw, int lh, int ox, int oy, float opacity)
{
    int lx = blockIdx.x * blockDim.x + threadIdx.x;
    int ly = blockIdx.y * blockDim.y + threadIdx.y;
    if (lx >= lw || ly >= lh) return;
    int x = ox + lx, y = oy + ly;
    if (x < 0 || y < 0 || x >= w || y >= h) return;
    const unsigned char* l = logo + (ly * lw + lx) * 4;
    float a = (l[3] / 255.f) * opacity;
    unsigned char* o = img + (y * w + x) * 3;
    o[0] = sat(o[0] * (1.f - a) + l[0] * a);
    o[1] = sat(o[1] * (1.f - a) + l[1] * a);
    o[2] = sat(o[2] * (1.f - a) + l[2] * a);
}
"""

BLOCK = (16, 16, 1)


def grid_for(w, h):
    return (math.ceil(w / BLOCK[0]), math.ceil(h / BLOCK[1]), 1)


def mask_for(filter_code, params):
    """Coeficientes de las máscaras de convolución (documentados en el informe)."""
    if filter_code == "mean":
        k = int(params["kernel_size"])
        return k, np.full((k, k), 1.0 / (k * k), dtype=np.float32), 0
    if filter_code == "sharpen":
        s = float(params["strength"])
        m = np.array([[0, -s, 0], [-s, 1 + 4 * s, -s], [0, -s, 0]], dtype=np.float32)
        return 3, m, 0
    if filter_code == "laplacian":
        if int(params["neighbors"]) == 4:
            m = np.array([[0, 1, 0], [1, -4, 1], [0, 1, 0]], dtype=np.float32)
        else:
            m = np.array([[1, 1, 1], [1, -8, 1], [1, 1, 1]], dtype=np.float32)
        return 3, m, 1
    raise ValueError(filter_code)
