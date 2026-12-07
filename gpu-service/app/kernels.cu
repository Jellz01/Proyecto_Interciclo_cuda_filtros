// =============================================================================
// UPSGlam - Kernels CUDA propios (compilados en tiempo de ejecución con PyCUDA)
// -----------------------------------------------------------------------------
// Convenciones comunes:
//   * Imagen de entrada RGB entrelazada (R,G,B,R,G,B,...) en unsigned char.
//   * Indexación 2D: x = columna, y = fila. Un hilo = un píxel de salida.
//       x = blockIdx.x * blockDim.x + threadIdx.x
//       y = blockIdx.y * blockDim.y + threadIdx.y
//   * Límite de acceso: todo hilo con x >= width o y >= height retorna sin
//     escribir (el grid se redondea hacia arriba con ceil(W/bx), ceil(H/by)).
//   * Bordes en convoluciones: replicación del borde (clamp-to-edge).
//   * Los resultados "crudos" se escriben en float32 SIN recortar; un kernel
//     final (finalize_u8) aplica abs/escala/desplazamiento, redondea y recorta
//     a [0,255]. Así las pruebas pueden comparar valores antes del recorte.
// =============================================================================

#define MAX_MASK_SIZE 31
#define MAX_MASK_ELEMS (MAX_MASK_SIZE * MAX_MASK_SIZE)

// Máscara de convolución en memoria constante (caché de broadcast: todos los
// hilos de un warp leen el mismo coeficiente en la misma iteración).
__constant__ float c_mask[MAX_MASK_ELEMS];

__device__ __forceinline__ int clampi(int v, int lo, int hi)
{
    return v < lo ? lo : (v > hi ? hi : v);
}

__device__ __forceinline__ float clampf(float v, float lo, float hi)
{
    return fminf(fmaxf(v, lo), hi);
}

// -----------------------------------------------------------------------------
// 1) Convolución 2D genérica con máscara cuadrada ksize x ksize (impar) en
//    memoria constante. Sirve para Media, Nitidez y Laplaciano (por canal RGB).
//    Funciona con 1 canal (gris) o 3 canales (RGB entrelazado).
//    Salida: float32 sin recortar.
//    Nota: se implementa como correlación (sin voltear la máscara); como todas
//    las máscaras usadas son simétricas, el resultado es idéntico al de la
//    convolución.
// -----------------------------------------------------------------------------
extern "C" __global__ void conv2d(const unsigned char* __restrict__ src,
                                  float* __restrict__ dst,
                                  int width, int height, int channels, int ksize)
{
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= width || y >= height) return;

    int r = ksize / 2;
    for (int c = 0; c < channels; ++c) {
        float acc = 0.0f;
        for (int ky = -r; ky <= r; ++ky) {
            int yy = clampi(y + ky, 0, height - 1);
            for (int kx = -r; kx <= r; ++kx) {
                int xx = clampi(x + kx, 0, width - 1);
                acc += c_mask[(ky + r) * ksize + (kx + r)] *
                       (float)src[(yy * width + xx) * channels + c];
            }
        }
        dst[(y * width + x) * channels + c] = acc;
    }
}

// -----------------------------------------------------------------------------
// 2) Convolución 2D sobre entrada float32 (mismo c_mask). La usa el neón para
//    el brillo (desenfoque gaussiano de los bordes). Bordes: replicación.
// -----------------------------------------------------------------------------
extern "C" __global__ void conv2d_f32(const float* __restrict__ src,
                                      float* __restrict__ dst,
                                      int width, int height, int channels, int ksize)
{
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= width || y >= height) return;

    int r = ksize / 2;
    for (int c = 0; c < channels; ++c) {
        float acc = 0.0f;
        for (int ky = -r; ky <= r; ++ky) {
            int yy = clampi(y + ky, 0, height - 1);
            for (int kx = -r; kx <= r; ++kx) {
                int xx = clampi(x + kx, 0, width - 1);
                acc += c_mask[(ky + r) * ksize + (kx + r)] *
                       src[(yy * width + xx) * channels + c];
            }
        }
        dst[(y * width + x) * channels + c] = acc;
    }
}

// -----------------------------------------------------------------------------
// 3a) Neón - paso 1: bordes de color. Sobel 3x3 en CADA canal RGB:
//     e_c = gain * sqrt(Gx_c^2 + Gy_c^2) / 4   (/4 normaliza: escalón 0->255 da 255*gain)
//     Gx = [-1 0 1; -2 0 2; -1 0 1]   Gy = [-1 -2 -1; 0 0 0; 1 2 1]
// -----------------------------------------------------------------------------
extern "C" __global__ void neon_edges(const unsigned char* __restrict__ src,
                                      float* __restrict__ edges,
                                      int width, int height, float gain)
{
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= width || y >= height) return;

    int xm = clampi(x - 1, 0, width - 1), xp = clampi(x + 1, 0, width - 1);
    int ym = clampi(y - 1, 0, height - 1), yp = clampi(y + 1, 0, height - 1);

    for (int c = 0; c < 3; ++c) {
        float p00 = src[3 * (ym * width + xm) + c], p01 = src[3 * (ym * width + x) + c], p02 = src[3 * (ym * width + xp) + c];
        float p10 = src[3 * (y  * width + xm) + c],                                       p12 = src[3 * (y  * width + xp) + c];
        float p20 = src[3 * (yp * width + xm) + c], p21 = src[3 * (yp * width + x) + c], p22 = src[3 * (yp * width + xp) + c];
        float gx = (p02 + 2.0f * p12 + p22) - (p00 + 2.0f * p10 + p20);
        float gy = (p20 + 2.0f * p21 + p22) - (p00 + 2.0f * p01 + p02);
        edges[3 * (y * width + x) + c] = gain * sqrtf(gx * gx + gy * gy) * 0.25f;
    }
}

// -----------------------------------------------------------------------------
// 3a') Neón ARCOÍRIS - paso 1 (estilo por defecto). Sobel 3x3 sobre la
//     luminancia L = 0.299R + 0.587G + 0.114B; el color del borde NO sale de la
//     foto sino de un tono (hue) que recorre el arcoíris:
//       m   = gain * sqrt(Gx^2 + Gy^2) / 4
//       t   = clamp((m - thr) / (255 - thr), 0, 1)           (umbral: quita ruido)
//       e   = 255 * (1 - (1 - t)^3)                           (realza bordes suaves)
//       hue = fract(cycles * (x + y) / (W + H) + atan2(Gy, Gx) / (8*pi))
//       edges_c = e * (0.8 * hsv(hue)_c + 0.2)                (núcleo algo blanco)
//     hsv(h)_c = 1 - clamp(min(k, 4 - k), 0, 1), k = (n_c + 6h) mod 6, n = (5,3,1)
//     El brillo (paso 2) y la composición (paso 3) son los mismos del neón original.
// -----------------------------------------------------------------------------
__device__ __forceinline__ float lum_at(const unsigned char* src, int width, int height, int x, int y)
{
    int i = 3 * (clampi(y, 0, height - 1) * width + clampi(x, 0, width - 1));
    return 0.299f * (float)src[i] + 0.587f * (float)src[i + 1] + 0.114f * (float)src[i + 2];
}

extern "C" __global__ void neon_rainbow_edges(const unsigned char* __restrict__ src,
                                              float* __restrict__ edges,
                                              int width, int height,
                                              float gain, float thr, float cycles)
{
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= width || y >= height) return;

    float p00 = lum_at(src, width, height, x - 1, y - 1), p01 = lum_at(src, width, height, x, y - 1), p02 = lum_at(src, width, height, x + 1, y - 1);
    float p10 = lum_at(src, width, height, x - 1, y),                                                  p12 = lum_at(src, width, height, x + 1, y);
    float p20 = lum_at(src, width, height, x - 1, y + 1), p21 = lum_at(src, width, height, x, y + 1), p22 = lum_at(src, width, height, x + 1, y + 1);
    float gx = (p02 + 2.0f * p12 + p22) - (p00 + 2.0f * p10 + p20);
    float gy = (p20 + 2.0f * p21 + p22) - (p00 + 2.0f * p01 + p02);

    float m = gain * sqrtf(gx * gx + gy * gy) * 0.25f;
    float t = 1.0f - clampf((m - thr) / (255.0f - thr), 0.0f, 1.0f);
    float e = 255.0f * (1.0f - t * t * t);
    float h = cycles * (float)(x + y) / (float)(width + height) + atan2f(gy, gx) * 0.0397887357729738f;  // 1/(8*pi)
    h = h - floorf(h);

    const float n[3] = {5.0f, 3.0f, 1.0f};
    int o = 3 * (y * width + x);
    for (int c = 0; c < 3; ++c) {
        float k = fmodf(n[c] + 6.0f * h, 6.0f);
        float col = 1.0f - clampf(fminf(k, 4.0f - k), 0.0f, 1.0f);
        edges[o + c] = e * (0.8f * col + 0.2f);
    }
}

// -----------------------------------------------------------------------------
// 3b) Neón - paso 3: composición.
//     out = bg * orig + edges + glow_strength * glow
//     (glow = edges desenfocados con conv2d_f32 + máscara gaussiana)
// -----------------------------------------------------------------------------
extern "C" __global__ void neon_combine(const unsigned char* __restrict__ src,
                                        const float* __restrict__ edges,
                                        const float* __restrict__ glow,
                                        float* __restrict__ dst,
                                        int width, int height,
                                        float bg, float glow_strength)
{
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= width || y >= height) return;
    int i = 3 * (y * width + x);
    for (int c = 0; c < 3; ++c)
        dst[i + c] = bg * (float)src[i + c] + edges[i + c] + glow_strength * glow[i + c];
}

// -----------------------------------------------------------------------------
// 4) Óleo (filtro de Kuwahara a color). No es una convolución: es un filtro
//    no lineal. Para cada píxel se evalúan 4 cuadrantes (r+1)x(r+1) que lo
//    contienen como esquina (sup-izq, sup-der, inf-izq, inf-der). Se elige el
//    de MENOR varianza (suma de varianzas de R, G y B) y el píxel toma el
//    color promedio de ese cuadrante. Resultado: zonas planas tipo pincelada
//    que conservan los bordes.
//    La varianza se compara en enteros exactos: n*S2 - S1^2 (sin errores de
//    redondeo); empates -> primer cuadrante en el orden anterior.
//    Bordes: replicación (todos los cuadrantes tienen n = (r+1)^2 muestras).
//    El radio r llega ya escalado a la resolución (filters.oleo_radius) y al
//    final se aumenta la saturación del color promedio (sat).
// -----------------------------------------------------------------------------
extern "C" __global__ void kuwahara(const unsigned char* __restrict__ src,
                                    float* __restrict__ dst,
                                    int width, int height, int r, float sat)
{
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= width || y >= height) return;

    const int ox[4] = {-r, 0, -r, 0};
    const int oy[4] = {-r, -r, 0, 0};
    int n = (r + 1) * (r + 1);
    long long best = -1;
    int bs0 = 0, bs1 = 0, bs2 = 0;

    for (int q = 0; q < 4; ++q) {
        int s0 = 0, s1 = 0, s2 = 0, q0 = 0, q1 = 0, q2 = 0;
        for (int dy = 0; dy <= r; ++dy) {
            int yy = clampi(y + oy[q] + dy, 0, height - 1);
            for (int dx = 0; dx <= r; ++dx) {
                int xx = clampi(x + ox[q] + dx, 0, width - 1);
                int i = 3 * (yy * width + xx);
                int a = src[i], b = src[i + 1], c = src[i + 2];
                s0 += a; s1 += b; s2 += c;
                q0 += a * a; q1 += b * b; q2 += c * c;
            }
        }
        long long var = ((long long)n * q0 - (long long)s0 * s0) +
                        ((long long)n * q1 - (long long)s1 * s1) +
                        ((long long)n * q2 - (long long)s2 * s2);
        if (best < 0 || var < best) { best = var; bs0 = s0; bs1 = s1; bs2 = s2; }
    }
    int o = 3 * (y * width + x);
    float m0 = (float)bs0 / (float)n, m1 = (float)bs1 / (float)n, m2 = (float)bs2 / (float)n;
    // Saturación: c' = L + sat * (c - L) -> colores más vivos, tipo pintura.
    float L = 0.299f * m0 + 0.587f * m1 + 0.114f * m2;
    dst[o] = L + sat * (m0 - L);
    dst[o + 1] = L + sat * (m1 - L);
    dst[o + 2] = L + sat * (m2 - L);
}

// -----------------------------------------------------------------------------
// 5) Aberración cromática + viñeta (transformación geométrica y de color).
//    d = (x - cx, y - cy), rn = |d| / rmax (rmax = media diagonal).
//    R se muestrea en p + k*d, B en p - k*d, G en p (k = strength), con
//    interpolación bilineal y bordes replicados -> franjas de color hacia las
//    orillas, como un lente barato. Luego viñeta: v = 1 - vignette * rn^2.
// -----------------------------------------------------------------------------
__device__ __forceinline__ float sample_bilinear(const unsigned char* img, int w, int h,
                                                 float fx, float fy, int c)
{
    int x0 = (int)floorf(fx), y0 = (int)floorf(fy);
    float ax = fx - (float)x0, ay = fy - (float)y0;
    int xa = clampi(x0, 0, w - 1), xb = clampi(x0 + 1, 0, w - 1);
    int ya = clampi(y0, 0, h - 1), yb = clampi(y0 + 1, 0, h - 1);
    float v00 = img[3 * (ya * w + xa) + c], v10 = img[3 * (ya * w + xb) + c];
    float v01 = img[3 * (yb * w + xa) + c], v11 = img[3 * (yb * w + xb) + c];
    return (1.0f - ay) * ((1.0f - ax) * v00 + ax * v10) + ay * ((1.0f - ax) * v01 + ax * v11);
}

extern "C" __global__ void chromatic_vignette(const unsigned char* __restrict__ src,
                                              float* __restrict__ dst,
                                              int width, int height,
                                              float strength, float vignette)
{
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= width || y >= height) return;

    float cx = 0.5f * (float)(width - 1), cy = 0.5f * (float)(height - 1);
    float dx = (float)x - cx, dy = (float)y - cy;
    float rmax = sqrtf(cx * cx + cy * cy);
    float rn2 = (dx * dx + dy * dy) / (rmax * rmax);
    float v = 1.0f - vignette * rn2;

    float r = sample_bilinear(src, width, height, (float)x + strength * dx, (float)y + strength * dy, 0);
    float g = (float)src[3 * (y * width + x) + 1];
    float b = sample_bilinear(src, width, height, (float)x - strength * dx, (float)y - strength * dy, 2);

    int o = 3 * (y * width + x);
    dst[o] = r * v; dst[o + 1] = g * v; dst[o + 2] = b * v;
}

// -----------------------------------------------------------------------------
// 6) Efecto institucional UPS: transformación de color + composición.
//    Por píxel:
//      a) t = luminancia/255.
//      b) Mapa de degradado (duotono) entre azul UPS (sombras) y amarillo UPS
//         (luces): duo = (1-t)*azul + t*amarillo.
//      c) Mezcla con el original: m = (1-intensity)*orig + intensity*duo.
//      d) Franja institucional inferior (si band_h > 0, filas y >= H-band_h):
//         m = (1-band_alpha)*m + band_alpha*azul.
//      e) Logotipo (RGBA) dentro del rectángulo [box_x, box_x+box_w) x
//         [box_y, box_y+box_h): se muestrea con interpolación bilineal y se
//         compone con la regla "over":
//           a = (alpha_logo/255) * logo_opacity
//           out = a*logo + (1-a)*m
//    Salida: float32 RGB (valores ya en [0,255] por construcción; igualmente
//    pasa por finalize_u8 para redondear).
// -----------------------------------------------------------------------------
__device__ __forceinline__ float logo_tex(const unsigned char* logo, int lw, int lh,
                                          int lx, int ly, int c)
{
    lx = clampi(lx, 0, lw - 1);
    ly = clampi(ly, 0, lh - 1);
    return (float)logo[4 * (ly * lw + lx) + c];
}

extern "C" __global__ void ups_effect(const unsigned char* __restrict__ src,
                                      float* __restrict__ dst,
                                      int width, int height,
                                      const unsigned char* __restrict__ logo,
                                      int lw, int lh,
                                      int box_x, int box_y, int box_w, int box_h,
                                      int band_h, float band_alpha,
                                      float intensity, float logo_opacity,
                                      float c1r, float c1g, float c1b,
                                      float c2r, float c2g, float c2b)
{
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= width || y >= height) return;

    int i = 3 * (y * width + x);
    float r = src[i], g = src[i + 1], b = src[i + 2];

    // a) + b) duotono
    float t = (0.299f * r + 0.587f * g + 0.114f * b) / 255.0f;
    float dr = (1.0f - t) * c1r + t * c2r;
    float dg = (1.0f - t) * c1g + t * c2g;
    float db = (1.0f - t) * c1b + t * c2b;

    // c) mezcla con el original
    float mr = (1.0f - intensity) * r + intensity * dr;
    float mg = (1.0f - intensity) * g + intensity * dg;
    float mb = (1.0f - intensity) * b + intensity * db;

    // d) franja institucional
    if (band_h > 0 && y >= height - band_h) {
        mr = (1.0f - band_alpha) * mr + band_alpha * c1r;
        mg = (1.0f - band_alpha) * mg + band_alpha * c1g;
        mb = (1.0f - band_alpha) * mb + band_alpha * c1b;
    }

    // e) logotipo con muestreo bilineal y composición alfa
    if (lw > 0 && x >= box_x && x < box_x + box_w && y >= box_y && y < box_y + box_h) {
        float u = ((float)(x - box_x) + 0.5f) * (float)lw / (float)box_w - 0.5f;
        float v = ((float)(y - box_y) + 0.5f) * (float)lh / (float)box_h - 0.5f;
        int u0 = (int)floorf(u), v0 = (int)floorf(v);
        float fu = u - (float)u0, fv = v - (float)v0;

        float s[4];
        for (int c = 0; c < 4; ++c) {
            float a00 = logo_tex(logo, lw, lh, u0,     v0,     c);
            float a10 = logo_tex(logo, lw, lh, u0 + 1, v0,     c);
            float a01 = logo_tex(logo, lw, lh, u0,     v0 + 1, c);
            float a11 = logo_tex(logo, lw, lh, u0 + 1, v0 + 1, c);
            s[c] = (1.0f - fv) * ((1.0f - fu) * a00 + fu * a10) +
                   fv          * ((1.0f - fu) * a01 + fu * a11);
        }
        float a = (s[3] / 255.0f) * logo_opacity;
        mr = a * s[0] + (1.0f - a) * mr;
        mg = a * s[1] + (1.0f - a) * mg;
        mb = a * s[2] + (1.0f - a) * mb;
    }

    dst[i] = mr; dst[i + 1] = mg; dst[i + 2] = mb;
}

// -----------------------------------------------------------------------------
// 7) Sobel A COLOR (dos máscaras 3x3) y Relieve (emboss) A COLOR 3x3.
//    Ambos se aplican a CADA canal R, G, B por separado (bordes replicados),
//    así el resultado conserva el color de la imagen (nada en gris):
//      sobel  : v_c = scale * sqrt(Gx_c^2 + Gy_c^2)
//               Gx = [-1 0 1; -2 0 2; -1 0 1]   Gy = [-1 -2 -1; 0 0 0; 1 2 1]
//      relieve: v_c = C_c + strength * sum(D * C_c),  D = [-2 -1 0; -1 0 1; 0 1 2]
//               D (suma 0) es la derivada direccional del relieve; con
//               strength = 1 equivale a la máscara clásica [-2 -1 0; -1 1 1; 0 1 2].
//               Zonas planas conservan su color original; los bordes se
//               iluminan o sombrean según la dirección (sin desplazamiento +128).
// -----------------------------------------------------------------------------
__device__ __forceinline__ float px_at(const unsigned char* src, int width, int height, int x, int y, int c)
{
    return (float)src[3 * (clampi(y, 0, height - 1) * width + clampi(x, 0, width - 1)) + c];
}

extern "C" __global__ void sobel_rgb(const unsigned char* __restrict__ src,
                                     float* __restrict__ dst,
                                     int width, int height, float scale)
{
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= width || y >= height) return;

    int o = 3 * (y * width + x);
    for (int c = 0; c < 3; ++c) {
        float p00 = px_at(src, width, height, x - 1, y - 1, c), p01 = px_at(src, width, height, x, y - 1, c), p02 = px_at(src, width, height, x + 1, y - 1, c);
        float p10 = px_at(src, width, height, x - 1, y, c),                                                    p12 = px_at(src, width, height, x + 1, y, c);
        float p20 = px_at(src, width, height, x - 1, y + 1, c), p21 = px_at(src, width, height, x, y + 1, c), p22 = px_at(src, width, height, x + 1, y + 1, c);
        float gx = (p02 + 2.0f * p12 + p22) - (p00 + 2.0f * p10 + p20);
        float gy = (p20 + 2.0f * p21 + p22) - (p00 + 2.0f * p01 + p02);
        dst[o + c] = scale * sqrtf(gx * gx + gy * gy);
    }
}

extern "C" __global__ void emboss_rgb(const unsigned char* __restrict__ src,
                                      float* __restrict__ dst,
                                      int width, int height, float strength)
{
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= width || y >= height) return;

    int o = 3 * (y * width + x);
    for (int c = 0; c < 3; ++c) {
        float d = -2.0f * px_at(src, width, height, x - 1, y - 1, c) - px_at(src, width, height, x, y - 1, c)
                  - px_at(src, width, height, x - 1, y, c) + px_at(src, width, height, x + 1, y, c)
                  + px_at(src, width, height, x, y + 1, c) + 2.0f * px_at(src, width, height, x + 1, y + 1, c);
        dst[o + c] = px_at(src, width, height, x, y, c) + strength * d;
    }
}

// -----------------------------------------------------------------------------
// 7b) Laplaciano a color: monta los bordes sobre la foto atenuada.
//     raw[i] = background * src[i] + |raw[i]|   (in situ sobre el laplaciano)
//     Grid 1D sobre n = W*H*3 elementos (cada canal por separado).
// -----------------------------------------------------------------------------
extern "C" __global__ void edges_over_image(const unsigned char* __restrict__ src,
                                            float* __restrict__ raw,
                                            int n, float background)
{
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i >= n) return;
    raw[i] = background * (float)src[i] + fabsf(raw[i]);
}

// -----------------------------------------------------------------------------
// 8) Finalización: float32 crudo -> uint8 para visualización.
//    v' = clamp(round((use_abs ? |v| : v) * scale + offset), 0, 255)
//    Grid 1D sobre n = W*H*C elementos.
// -----------------------------------------------------------------------------
extern "C" __global__ void finalize_u8(const float* __restrict__ src,
                                       unsigned char* __restrict__ dst,
                                       int n, float scale, float offset, int use_abs)
{
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i >= n) return;
    float v = src[i];
    if (use_abs) v = fabsf(v);
    v = v * scale + offset;
    dst[i] = (unsigned char)clampf(rintf(v), 0.0f, 255.0f);
}
