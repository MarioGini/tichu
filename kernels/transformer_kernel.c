// Encoder layers of the rank-token value / play transformer and the belief net
// (lib/agents/nn/value_transformer.dart, rl/value/value_transformer.py) for the
// headless runner, in float32: a batch of positions per call. The web app
// runs it as wasm (kernels/build_web.sh: the portable paths, auto-vectorized
// to SIMD128, the products blocked by hand, with web/libc.c as its C
// library).
//
// Pre-norm layers: x += out(attention(norm1(x))); x += down(relu(up(norm2(x)))).
// Weights are stored transposed (inputs x outputs). The products run on
// one of two paths (tf_set_mode):
//   MODE_FP32 (default): float32 with fused multiply-adds; on AVX-512 a
//     register-blocked kernel (6 rows x 64 outputs of partial sums held in
//     24 vector registers while the inputs stream through).
//   MODE_AMX_BF16: the matrices and the products' inputs rounded to bf16
//     and multiplied on the AMX tiles, float32 sums; norms, attention and
//     the residual stay float32. Faster on large batches, less precise.
// The tokens' inputs and outputs are doubles (Dart's Float64List).
//
// MODE_FP32 rounds differently with and without AVX-512 (fused
// multiply-adds, sums in another order, a polynomial exp), so its last
// bits, and in rare close calls a search's choice, depend on the CPU:
// compare bots on one machine (a duel already does).
//
// API (all sizes in floats):
//   tf_new(dim, heads, layers)          -> handle
//   tf_param(handle, layer, which)      -> buffer to fill (see PARAMS)
//   tf_supports(mode)                   -> 1 if this CPU / OS / build runs it
//   tf_set_mode(handle, mode)           -> 1 (0 if unsupported, or for
//                                          MODE_AMX_BF16 a dim that is not a
//                                          multiple of 32); call after
//                                          filling the params
//   tf_encode(handle, batch, tokens, x, all_tokens)
//     x: batch * tokens * dim doubles, updated in place; without
//     all_tokens the last layer updates token 0 of each position only.
#define _GNU_SOURCE  // syscall()
#include <math.h>
#include <stdlib.h>
#include <string.h>

#if defined(__AVX512F__)
#include <immintrin.h>
#endif
#if defined(__wasm_simd128__)
#include <wasm_simd128.h>
#endif
#if defined(__AMX_TILE__) && defined(__AMX_BF16__) && \
    defined(__AVX512BF16__) && defined(__linux__)
#define HAVE_AMX 1
#include <sys/syscall.h>
#include <unistd.h>
#endif

enum {
  NORM1_W, NORM1_B, QKV_W, QKV_B, OUT_W, OUT_B,
  NORM2_W, NORM2_B, UP_W, UP_B, DOWN_W, DOWN_B, PARAMS
};

enum { MODE_FP32, MODE_AMX_BF16 };

typedef struct {
  int dim, heads, layers;
  float **params;  // layers * PARAMS
  int mode;
  // MODE_AMX_BF16: per layer and PARAMS index, the packed matrix (NULL for
  // vectors), and the rows' bf16 inputs.
  unsigned short **packed;
  unsigned short *rows_bf16;
  // Scratch, grown to the largest batch * tokens seen.
  int capacity;
  float *x, *normed, *qkv, *attended, *hidden, *delta;
} tf_net;

// Zeroed memory on a cache-line boundary, so that a 64-byte vector load
// never straddles two lines (malloc only promises 16 bytes).
static void *alloc_lines(size_t bytes) {
  size_t rounded = (bytes + 63) / 64 * 64;
  void *p = aligned_alloc(64, rounded ? rounded : 64);
  if (p) memset(p, 0, rounded);
  return p;
}

static size_t param_size(int dim, int which) {
  switch (which) {
    case QKV_W: return (size_t)dim * 3 * dim;
    case QKV_B: return 3 * (size_t)dim;
    case OUT_W: return (size_t)dim * dim;
    case UP_W: return (size_t)dim * 2 * dim;
    case UP_B: return 2 * (size_t)dim;
    case DOWN_W: return 2 * (size_t)dim * dim;
    default: return (size_t)dim;
  }
}

void *tf_new(int dim, int heads, int layers) {
  if (dim <= 0 || heads <= 0 || dim % heads != 0 || layers <= 0) return NULL;
  tf_net *net = calloc(1, sizeof(tf_net));
  if (!net) return NULL;
  net->dim = dim;
  net->heads = heads;
  net->layers = layers;
  net->params = calloc((size_t)layers * PARAMS, sizeof(float *));
  if (!net->params) return NULL;
  for (int l = 0; l < layers; l++) {
    for (int p = 0; p < PARAMS; p++) {
      net->params[l * PARAMS + p] = alloc_lines(param_size(dim, p) * sizeof(float));
      if (!net->params[l * PARAMS + p]) return NULL;
    }
  }
  return net;
}

float *tf_param(void *handle, int layer, int which) {
  tf_net *net = handle;
  if (layer < 0 || layer >= net->layers || which < 0 || which >= PARAMS) {
    return NULL;
  }
  return net->params[layer * PARAMS + which];
}

static int grow(tf_net *net, int rows) {
  if (rows <= net->capacity) return 1;
  int d = net->dim;
  float **buffers[] = {&net->x, &net->normed, &net->qkv, &net->attended,
                       &net->hidden, &net->delta};
  size_t widths[] = {d, d, 3 * (size_t)d, d, 2 * (size_t)d, d};
  for (int i = 0; i < 6; i++) {
    free(*buffers[i]);
    *buffers[i] = alloc_lines((size_t)rows * widths[i] * sizeof(float));
    if (!*buffers[i]) return 0;
  }
  if (net->mode == MODE_AMX_BF16) {
    // Padded to whole 16-row tiles, the widest input (2 * dim).
    size_t padded = ((size_t)rows + 15) / 16 * 16;
    free(net->rows_bf16);
    net->rows_bf16 = alloc_lines(padded * 2 * d * sizeof(unsigned short));
    if (!net->rows_bf16) return 0;
  }
  net->capacity = rows;
  return 1;
}

static void layer_norm(const float *x, const float *w, const float *b,
                       int dim, float *out) {
#if defined(__AVX512F__)
  if (dim % 16 == 0) {
    __m512 sum = _mm512_setzero_ps();
    for (int i = 0; i < dim; i += 16) sum = _mm512_add_ps(sum, _mm512_loadu_ps(x + i));
    __m512 mean = _mm512_set1_ps(_mm512_reduce_add_ps(sum) / dim);
    __m512 squares = _mm512_setzero_ps();
    for (int i = 0; i < dim; i += 16) {
      __m512 d = _mm512_sub_ps(_mm512_loadu_ps(x + i), mean);
      squares = _mm512_fmadd_ps(d, d, squares);
    }
    __m512 inv = _mm512_set1_ps(
        1.0f / sqrtf(_mm512_reduce_add_ps(squares) / dim + 1e-5f));
    for (int i = 0; i < dim; i += 16) {
      __m512 d = _mm512_mul_ps(_mm512_sub_ps(_mm512_loadu_ps(x + i), mean), inv);
      _mm512_storeu_ps(out + i, _mm512_fmadd_ps(d, _mm512_loadu_ps(w + i),
                                                _mm512_loadu_ps(b + i)));
    }
    return;
  }
#endif
  // Four partial sums: the compiler may not reorder a single one into SIMD.
  float sums[4] = {0}, squares[4] = {0};
  for (int i = 0; i < dim; i++) sums[i % 4] += x[i];
  float mean = (sums[0] + sums[1] + sums[2] + sums[3]) / dim;
  for (int i = 0; i < dim; i++) {
    float d = x[i] - mean;
    squares[i % 4] += d * d;
  }
  float variance = squares[0] + squares[1] + squares[2] + squares[3];
  float inv = 1.0f / sqrtf(variance / dim + 1e-5f);
  for (int i = 0; i < dim; i++) out[i] = (x[i] - mean) * inv * w[i] + b[i];
}

// out = W x + b for one row, W transposed (inputs x outputs).
static void linear(const float *restrict x, const float *restrict wt,
                   const float *restrict b, int inputs, int outputs,
                   float *restrict out) {
  memcpy(out, b, (size_t)outputs * sizeof(float));
  for (int i = 0; i < inputs; i++) {
    float xi = x[i];
    const float *row = wt + (size_t)i * outputs;
    for (int o = 0; o < outputs; o++) out[o] += xi * row[o];
  }
}

#if defined(__AVX512F__)
// Rows per block: 6 x 4 vectors of sums, 4 of weights and a broadcast
// fill 29 of the 32 vector registers.
#define ROWS 6
// y = W x + b for R rows (R <= ROWS) and outputs [o, o + 64): the 4 x R
// partial sums stay in registers over all the inputs.
static inline __attribute__((always_inline)) void block_avx512(
    const float *x, int xs, const float *wt, const float *b, int inputs,
    int outputs, float *y, int ys, int o, const int R) {
  __m512 acc[ROWS][4];
  for (int r = 0; r < R; r++) {
    for (int j = 0; j < 4; j++) acc[r][j] = _mm512_loadu_ps(b + o + 16 * j);
  }
  const float *w = wt + o;
  for (int i = 0; i < inputs; i++, w += outputs) {
    __m512 w0 = _mm512_loadu_ps(w), w1 = _mm512_loadu_ps(w + 16),
           w2 = _mm512_loadu_ps(w + 32), w3 = _mm512_loadu_ps(w + 48);
    for (int r = 0; r < R; r++) {
      __m512 a = _mm512_set1_ps(x[(size_t)r * xs + i]);
      acc[r][0] = _mm512_fmadd_ps(a, w0, acc[r][0]);
      acc[r][1] = _mm512_fmadd_ps(a, w1, acc[r][1]);
      acc[r][2] = _mm512_fmadd_ps(a, w2, acc[r][2]);
      acc[r][3] = _mm512_fmadd_ps(a, w3, acc[r][3]);
    }
  }
  for (int r = 0; r < R; r++) {
    for (int j = 0; j < 4; j++) {
      _mm512_storeu_ps(y + (size_t)r * ys + o + 16 * j, acc[r][j]);
    }
  }
}
#endif

#if defined(__wasm_simd128__)
// The wasm SIMD128 version of block_avx512: R rows (R <= WASM_ROWS) x
// 4 * WASM_VECTORS outputs of sums in registers (4 x 2: the best in V8,
// whose x64 code has 16 vector registers). A multiply then an add: plain
// SIMD128 has no fused multiply-add (relaxed SIMD's gained 4%).
#define WASM_ROWS 4
#define WASM_VECTORS 2
static inline __attribute__((always_inline)) void block_simd128(
    const float *x, int xs, const float *wt, const float *b, int inputs,
    int outputs, float *y, int ys, int o, const int R) {
  v128_t acc[WASM_ROWS][WASM_VECTORS];
  for (int r = 0; r < R; r++) {
    for (int j = 0; j < WASM_VECTORS; j++) acc[r][j] = wasm_v128_load(b + o + 4 * j);
  }
  const float *w = wt + o;
  for (int i = 0; i < inputs; i++, w += outputs) {
    v128_t wv[WASM_VECTORS];
    for (int j = 0; j < WASM_VECTORS; j++) wv[j] = wasm_v128_load(w + 4 * j);
    for (int r = 0; r < R; r++) {
      v128_t a = wasm_f32x4_splat(x[(size_t)r * xs + i]);
      for (int j = 0; j < WASM_VECTORS; j++) {
        acc[r][j] = wasm_f32x4_add(acc[r][j], wasm_f32x4_mul(a, wv[j]));
      }
    }
  }
  for (int r = 0; r < R; r++) {
    for (int j = 0; j < WASM_VECTORS; j++) {
      wasm_v128_store(y + (size_t)r * ys + o + 4 * j, acc[r][j]);
    }
  }
}
#endif

// y[r] = W x[r] + b for rows r < n (x and y rows `xs` and `ys` floats
// apart).
static void linear_rows_fp32(const float *x, int xs, int n, const float *wt,
                             const float *b, int inputs, int outputs,
                             float *y, int ys) {
#if defined(__AVX512F__)
  if (outputs % 64 == 0) {
    // Output strips outside, row blocks inside: a strip's weights (inputs
    // x 64 floats, 32 KB for 128 inputs) stay in the L1 cache while every
    // row block streams past them.
    for (int o = 0; o < outputs; o += 64) {
      int r = 0;
      for (; r + ROWS <= n; r += ROWS) {
        block_avx512(x + (size_t)r * xs, xs, wt, b, inputs, outputs,
                     y + (size_t)r * ys, ys, o, ROWS);
      }
      const float *xr = x + (size_t)r * xs;
      float *yr = y + (size_t)r * ys;
      switch (n - r) {
        case 0: break;
        case 1: block_avx512(xr, xs, wt, b, inputs, outputs, yr, ys, o, 1); break;
        case 2: block_avx512(xr, xs, wt, b, inputs, outputs, yr, ys, o, 2); break;
        case 3: block_avx512(xr, xs, wt, b, inputs, outputs, yr, ys, o, 3); break;
        case 4: block_avx512(xr, xs, wt, b, inputs, outputs, yr, ys, o, 4); break;
        default: block_avx512(xr, xs, wt, b, inputs, outputs, yr, ys, o, 5);
      }
    }
    return;
  }
#endif
#if defined(__wasm_simd128__)
  if (outputs % (4 * WASM_VECTORS) == 0) {
    for (int o = 0; o < outputs; o += 4 * WASM_VECTORS) {
      int r = 0;
      for (; r + WASM_ROWS <= n; r += WASM_ROWS) {
        block_simd128(x + (size_t)r * xs, xs, wt, b, inputs, outputs,
                      y + (size_t)r * ys, ys, o, WASM_ROWS);
      }
      for (; r < n; r++) {
        block_simd128(x + (size_t)r * xs, xs, wt, b, inputs, outputs,
                      y + (size_t)r * ys, ys, o, 1);
      }
    }
    return;
  }
#endif
  // Elsewhere: blocks of 4 rows share each loaded weight row.
  int r = 0;
  for (; r + 4 <= n; r += 4) {
    float *restrict y0 = y + (size_t)r * ys, *restrict y1 = y0 + ys,
                    *restrict y2 = y1 + ys, *restrict y3 = y2 + ys;
    const float *x0 = x + (size_t)r * xs, *x1 = x0 + xs, *x2 = x1 + xs,
                *x3 = x2 + xs;
    memcpy(y0, b, (size_t)outputs * sizeof(float));
    memcpy(y1, b, (size_t)outputs * sizeof(float));
    memcpy(y2, b, (size_t)outputs * sizeof(float));
    memcpy(y3, b, (size_t)outputs * sizeof(float));
    for (int i = 0; i < inputs; i++) {
      const float *restrict row = wt + (size_t)i * outputs;
      float a0 = x0[i], a1 = x1[i], a2 = x2[i], a3 = x3[i];
      for (int o = 0; o < outputs; o++) {
        float w = row[o];
        y0[o] += a0 * w;
        y1[o] += a1 * w;
        y2[o] += a2 * w;
        y3[o] += a3 * w;
      }
    }
  }
  for (; r < n; r++) {
    linear(x + (size_t)r * xs, wt, b, inputs, outputs, y + (size_t)r * ys);
  }
}

#if defined(HAVE_AMX)
// Round to nearest even bf16.
static unsigned short to_bf16(float f) {
  unsigned int u;
  memcpy(&u, &f, 4);
  u += 0x7fff + ((u >> 16) & 1);
  return (unsigned short)(u >> 16);
}

// The packed layout of an inputs x outputs matrix (inputs % 32 == 0,
// outputs % 16 == 0): for each 16-output column tile, for each 32-input
// step, a 16 x 16 tile of input pairs (VNNI): element [i/2][o][i%2].
static unsigned short *pack_bf16(const float *wt, int inputs, int outputs) {
  unsigned short *p = alloc_lines((size_t)inputs * outputs * sizeof *p);
  if (!p) return NULL;
  size_t at = 0;
  for (int c = 0; c < outputs; c += 16) {
    for (int k = 0; k < inputs; k += 32) {
      for (int pair = 0; pair < 16; pair++) {
        for (int o = 0; o < 16; o++) {
          for (int e = 0; e < 2; e++) {
            p[at++] = to_bf16(wt[(size_t)(k + 2 * pair + e) * outputs + c + o]);
          }
        }
      }
    }
  }
  return p;
}

typedef struct {
  unsigned char palette, start_row, reserved[14];
  unsigned short colsb[16];
  unsigned char rows[16];
} tile_config;

// The matrices among PARAMS, in the bf16 tile layout of MODE_AMX_BF16.
static const int MATRICES[] = {QKV_W, OUT_W, UP_W, DOWN_W};

// Tiles 0-3: sums (16 rows x 16 floats); 4: inputs (16 rows x 32 bf16);
// 5-7: weights (16 pairs x 16 outputs x 2 bf16).
static void configure_tiles(void) {
  tile_config c;
  memset(&c, 0, sizeof c);
  c.palette = 1;
  for (int t = 0; t < 8; t++) {
    c.colsb[t] = 64;
    c.rows[t] = 16;
  }
  _tile_loadconfig(&c);
}

// The AMX version of linear_rows_fp32 on the packed matrix `pw`.
static void linear_rows_amx(tf_net *net, const float *x, int xs, int n,
                            const unsigned short *pw, const float *b,
                            int inputs, int outputs, float *y, int ys) {
  size_t padded = ((size_t)n + 15) / 16 * 16;
  unsigned short *a = net->rows_bf16;
  for (int r = 0; r < n; r++) {
    const float *xr = x + (size_t)r * xs;
    for (int i = 0; i < inputs; i += 32) {
      __m512bh pair = _mm512_cvtne2ps_pbh(_mm512_loadu_ps(xr + i + 16),
                                          _mm512_loadu_ps(xr + i));
      _mm512_storeu_si512(a + (size_t)r * inputs + i, (__m512i)pair);
    }
  }
  memset(a + (size_t)n * inputs, 0,
         (padded - n) * inputs * sizeof(unsigned short));
  _Alignas(64) float out[4][16 * 16];
  size_t tile = 16 * 32;  // bf16 per packed weight tile
  size_t column = (size_t)inputs / 32 * tile;
  for (size_t r = 0; r < padded; r += 16) {
    const unsigned short *ar = a + r * inputs;
    for (int c = 0; c < outputs; c += 64) {
      int tiles = (outputs - c) / 16 < 4 ? (outputs - c) / 16 : 4;
      _tile_zero(0);
      _tile_zero(1);
      _tile_zero(2);
      _tile_zero(3);
      const unsigned short *w = pw + (size_t)c / 16 * column;
      for (int k = 0; k < inputs; k += 32) {
        _tile_loadd(4, ar + k, inputs * 2);
        const unsigned short *wk = w + (size_t)k / 32 * tile;
        _tile_loadd(5, wk, 64);
        _tile_dpbf16ps(0, 4, 5);
        if (tiles > 1) {
          _tile_loadd(6, wk + column, 64);
          _tile_dpbf16ps(1, 4, 6);
        }
        if (tiles > 2) {
          _tile_loadd(7, wk + 2 * column, 64);
          _tile_dpbf16ps(2, 4, 7);
        }
        if (tiles > 3) {
          _tile_loadd(5, wk + 3 * column, 64);
          _tile_dpbf16ps(3, 4, 5);
        }
      }
      _tile_stored(0, out[0], 64);
      _tile_stored(1, out[1], 64);
      _tile_stored(2, out[2], 64);
      _tile_stored(3, out[3], 64);
      int rows = n - (int)r < 16 ? n - (int)r : 16;
      for (int t = 0; t < tiles; t++) {
        for (int q = 0; q < rows; q++) {
          float *yq = y + (r + q) * (size_t)ys + c + 16 * t;
          const float *bq = b + c + 16 * t;
          _mm512_storeu_ps(yq, _mm512_add_ps(_mm512_loadu_ps(out[t] + q * 16),
                                             _mm512_loadu_ps(bq)));
        }
      }
    }
  }
}
#endif

static void linear_rows(tf_net *net, const float *x, int xs, int n, int l,
                        int which, int inputs, int outputs, float *y,
                        int ys) {
  float **p = net->params + l * PARAMS;
#if defined(HAVE_AMX)
  if (net->mode == MODE_AMX_BF16) {
    linear_rows_amx(net, x, xs, n, net->packed[l * PARAMS + which],
                    p[which + 1], inputs, outputs, y, ys);
    return;
  }
#endif
  linear_rows_fp32(x, xs, n, p[which], p[which + 1], inputs, outputs, y, ys);
}

int tf_supports(int mode) {
  if (mode == MODE_FP32) return 1;
#if defined(HAVE_AMX)
  // Linux hands out the tile state only on request (ARCH_REQ_XCOMP_PERM
  // for XFEATURE_XTILEDATA); it refuses CPUs without AMX.
  return mode == MODE_AMX_BF16 && syscall(SYS_arch_prctl, 0x1023, 18) == 0;
#else
  return 0;
#endif
}

int tf_set_mode(void *handle, int mode) {
  tf_net *net = handle;
  if (!tf_supports(mode)) return 0;
  if (mode == MODE_FP32) {
    net->mode = mode;
    return 1;
  }
#if defined(HAVE_AMX)
  if (net->dim % 32 != 0) return 0;
  if (!net->packed) {
    // Kept only once every matrix is packed.
    size_t count = (size_t)net->layers * PARAMS;
    unsigned short **packed = calloc(count, sizeof *packed);
    if (!packed) return 0;
    int ok = 1;
    for (int l = 0; ok && l < net->layers; l++) {
      for (int m = 0; ok && m < 4; m++) {
        int which = MATRICES[m];
        int d = net->dim;
        int inputs = which == DOWN_W ? 2 * d : d;
        int outputs = (int)(param_size(d, which) / inputs);
        packed[l * PARAMS + which] =
            pack_bf16(net->params[l * PARAMS + which], inputs, outputs);
        ok = packed[l * PARAMS + which] != NULL;
      }
    }
    if (!ok) {
      for (size_t i = 0; i < count; i++) free(packed[i]);
      free(packed);
      return 0;
    }
    net->packed = packed;
  }
  net->mode = mode;
  net->capacity = 0;  // grow() allocates the bf16 rows
  return 1;
#else
  return 0;
#endif
}

#if defined(__AVX512F__)
// e^x per lane for x <= 0 (Cephes expf: a degree-6 polynomial on the
// remainder after powers of two), within 2 ulp.
static inline __m512 exp_ps(__m512 x) {
  x = _mm512_max_ps(x, _mm512_set1_ps(-87.0f));
  __m512 n = _mm512_roundscale_ps(
      _mm512_mul_ps(x, _mm512_set1_ps(1.44269504088896341f)),
      _MM_FROUND_TO_NEAREST_INT | _MM_FROUND_NO_EXC);
  __m512 r = _mm512_fnmadd_ps(n, _mm512_set1_ps(0.693359375f), x);
  r = _mm512_fnmadd_ps(n, _mm512_set1_ps(-2.12194440e-4f), r);
  __m512 y = _mm512_set1_ps(1.9875691500e-4f);
  y = _mm512_fmadd_ps(y, r, _mm512_set1_ps(1.3981999507e-3f));
  y = _mm512_fmadd_ps(y, r, _mm512_set1_ps(8.3334519073e-3f));
  y = _mm512_fmadd_ps(y, r, _mm512_set1_ps(4.1665795894e-2f));
  y = _mm512_fmadd_ps(y, r, _mm512_set1_ps(1.6666665459e-1f));
  y = _mm512_fmadd_ps(y, r, _mm512_set1_ps(5.0000001201e-1f));
  y = _mm512_fmadd_ps(_mm512_mul_ps(y, r), r, _mm512_add_ps(r, _mm512_set1_ps(1.0f)));
  return _mm512_scalef_ps(y, n);
}

// attend() for up to 32 tokens and heads 16 floats wide or a multiple of
// it (up to 128): each position's keys transposed once (all heads), so a
// query's 32 scores take one broadcast and two fused multiply-adds per
// dimension. Queries go 4 at a time, so their sums form independent
// chains that fill the pipeline rather than wait on one another.
#define QUERIES 4
static void attend_avx512(tf_net *net, int batch, int tokens, int queries) {
  int d = net->dim, width = d / net->heads;
  float scaling = 1.0f / sqrtf((float)width);
  __mmask16 low = tokens >= 16 ? 0xffff : (__mmask16)((1u << tokens) - 1);
  __mmask16 high = tokens > 16 ? (__mmask16)((1u << (tokens - 16)) - 1) : 0;
  static _Thread_local _Alignas(64) float keys[512 * 32];  // d x 32 tokens, d <= 512
  _Alignas(64) float weights[QUERIES][32];
  // Columns u >= tokens stay zero: only u < tokens is ever written.
  memset(keys, 0, (size_t)d * 32 * sizeof(float));
  __m512 scale = _mm512_set1_ps(scaling);
  for (int n = 0; n < batch; n++) {
    const float *qkv = net->qkv + (size_t)n * tokens * 3 * d;
    for (int u = 0; u < tokens; u++) {
      const float *k = qkv + (size_t)u * 3 * d + d;
      for (int i = 0; i < d; i++) keys[i * 32 + u] = k[i];
    }
    for (int from = 0; from < d; from += width) {
      for (int t0 = 0; t0 < queries; t0 += QUERIES) {
        int count = queries - t0 < QUERIES ? queries - t0 : QUERIES;
        __m512 s0[QUERIES], s1[QUERIES];
        for (int j = 0; j < QUERIES; j++) {
          s0[j] = _mm512_setzero_ps();
          s1[j] = _mm512_setzero_ps();
        }
        const float *q = qkv + (size_t)t0 * 3 * d + from;
        for (int i = 0; i < width; i++) {
          __m512 k0 = _mm512_loadu_ps(keys + (from + i) * 32);
          __m512 k1 = _mm512_loadu_ps(keys + (from + i) * 32 + 16);
          for (int j = 0; j < count; j++) {
            __m512 qi = _mm512_set1_ps(q[(size_t)j * 3 * d + i]);
            s0[j] = _mm512_fmadd_ps(qi, k0, s0[j]);
            s1[j] = _mm512_fmadd_ps(qi, k1, s1[j]);
          }
        }
        for (int j = 0; j < count; j++) {
          __m512 a0 = _mm512_mul_ps(s0[j], scale);
          __m512 a1 = _mm512_mul_ps(s1[j], scale);
          float top = _mm512_mask_reduce_max_ps(low, a0);
          if (high) {
            float top1 = _mm512_mask_reduce_max_ps(high, a1);
            if (top1 > top) top = top1;
          }
          __m512 tops = _mm512_set1_ps(top);
          __m512 e0 = _mm512_maskz_mov_ps(low, exp_ps(_mm512_sub_ps(a0, tops)));
          __m512 e1 = _mm512_maskz_mov_ps(high, exp_ps(_mm512_sub_ps(a1, tops)));
          __m512 inv = _mm512_set1_ps(
              1.0f / (_mm512_reduce_add_ps(e0) + _mm512_reduce_add_ps(e1)));
          _mm512_storeu_ps(weights[j], _mm512_mul_ps(e0, inv));
          _mm512_storeu_ps(weights[j] + 16, _mm512_mul_ps(e1, inv));
        }
        for (int c = 0; c < width; c += 16) {
          __m512 sum[QUERIES];
          for (int j = 0; j < QUERIES; j++) sum[j] = _mm512_setzero_ps();
          const float *v = qkv + 2 * d + from + c;
          for (int u = 0; u < tokens; u++) {
            __m512 vu = _mm512_loadu_ps(v + (size_t)u * 3 * d);
            for (int j = 0; j < count; j++) {
              sum[j] = _mm512_fmadd_ps(_mm512_set1_ps(weights[j][u]), vu,
                                       sum[j]);
            }
          }
          for (int j = 0; j < count; j++) {
            float *a = net->attended + ((size_t)n * tokens + t0 + j) * d + from;
            _mm512_storeu_ps(a + c, sum[j]);
          }
        }
      }
    }
  }
}
#endif

#if defined(__wasm_simd128__)
// exp_ps in SIMD128 (0 below -87): web/libc.c's expf, four at a time.
static inline v128_t exp_simd128(v128_t x) {
#define F(v) wasm_f32x4_splat(v)
#define MADD(a, b, c) wasm_f32x4_add(wasm_f32x4_mul(a, b), c)
  v128_t kept = wasm_f32x4_ge(x, F(-87.0f));
  x = wasm_f32x4_pmax(x, F(-87.0f));
  v128_t n = wasm_f32x4_nearest(wasm_f32x4_mul(x, F(1.44269504088896341f)));
  v128_t r = MADD(n, F(-0.693359375f), x);
  r = MADD(n, F(2.12194440e-4f), r);
  v128_t y = MADD(F(1.9875691500e-4f), r, F(1.3981999507e-3f));
  y = MADD(y, r, F(8.3334519073e-3f));
  y = MADD(y, r, F(4.1665795894e-2f));
  y = MADD(y, r, F(1.6666665459e-1f));
  y = MADD(y, r, F(5.0000001201e-1f));
  y = MADD(wasm_f32x4_mul(y, r), r, wasm_f32x4_add(r, F(1.0f)));
#undef F
#undef MADD
  v128_t power = wasm_i32x4_shl(
      wasm_i32x4_add(wasm_i32x4_trunc_sat_f32x4(n), wasm_i32x4_splat(127)), 23);
  return wasm_v128_and(wasm_f32x4_mul(y, power), kept);
}
#endif

// Tokens per position (19; the belief net up to 143), a head's width.
#define MAX_TOKENS 256

// The softmax of x[0, n) in place; x[n, padded) becomes 0.
static void softmax(float *x, int n, int padded) {
  for (int u = n; u < padded; u++) x[u] = -INFINITY;
#if defined(__wasm_simd128__)
  v128_t tops = wasm_v128_load(x);
  for (int u = 4; u < padded; u += 4) tops = wasm_f32x4_pmax(tops, wasm_v128_load(x + u));
  float lanes[4];
  wasm_v128_store(lanes, tops);
  float top = lanes[0];
  for (int j = 1; j < 4; j++) top = lanes[j] > top ? lanes[j] : top;
  v128_t sums = wasm_f32x4_splat(0);
  for (int u = 0; u < padded; u += 4) {
    v128_t e = exp_simd128(wasm_f32x4_sub(wasm_v128_load(x + u), wasm_f32x4_splat(top)));
    wasm_v128_store(x + u, e);
    sums = wasm_f32x4_add(sums, e);
  }
  wasm_v128_store(lanes, sums);
  float z = lanes[0] + lanes[1] + lanes[2] + lanes[3];
#else
  float top = x[0], z = 0;
  for (int u = 1; u < n; u++) top = x[u] > top ? x[u] : top;
  for (int u = 0; u < padded; u++) z += x[u] = expf(x[u] - top);
#endif
  for (int u = 0; u < padded; u++) x[u] /= z;
}

// Self-attention of the first `queries` tokens of each position over all
// its tokens: net->qkv to net->attended.
static void attend(tf_net *net, int batch, int tokens, int queries) {
  int d = net->dim, heads = net->heads, width = d / heads;
#if defined(__AVX512F__)
  if (tokens <= 32 && width % 16 == 0 && width <= 128 && d <= 512) {
    attend_avx512(net, batch, tokens, queries);
    return;
  }
#endif
  // Per head two products: the scores (queries x transposed keys) and the
  // weighted values. Rows padded to whole blocks of 8.
  static _Thread_local float keys[MAX_TOKENS * MAX_TOKENS],
      values[MAX_TOKENS * MAX_TOKENS], weights[4 * MAX_TOKENS];
  static const float zeros[MAX_TOKENS];
  if (tokens > MAX_TOKENS || width > MAX_TOKENS) abort();
  int padded = (tokens + 7) / 8 * 8;
  float scaling = 1.0f / sqrtf((float)width);
  for (int n = 0; n < batch; n++) {
    const float *qkv = net->qkv + (size_t)n * tokens * 3 * d;
    float *attended = net->attended + (size_t)n * tokens * d;
    for (int from = 0; from < d; from += width) {
      for (int u = 0; u < padded; u++) {
        const float *k = qkv + (size_t)u * 3 * d + d + from;
        for (int i = 0; i < width; i++) {
          keys[i * padded + u] = u < tokens ? k[i] * scaling : 0;
        }
        if (u < tokens) memcpy(values + u * width, k + d, width * sizeof(float));
      }
      for (int t = 0; t < queries; t += 4) {
        int rows = queries - t < 4 ? queries - t : 4;
        linear_rows_fp32(qkv + (size_t)t * 3 * d + from, 3 * d, rows, keys,
                         zeros, width, padded, weights, padded);
        for (int r = 0; r < rows; r++) {
          softmax(weights + r * padded, tokens, padded);
        }
        linear_rows_fp32(weights, padded, rows, values, zeros, tokens, width,
                         attended + (size_t)t * d + from, d);
      }
    }
  }
}

static void encode_chunk(tf_net *net, int batch, int tokens, double *x,
                         int all_tokens) {
  int d = net->dim;
  int rows = batch * tokens;
  for (int i = 0; i < rows * d; i++) net->x[i] = (float)x[i];
  for (int l = 0; l < net->layers; l++) {
    float **p = net->params + l * PARAMS;
    int last = !all_tokens && l == net->layers - 1;
    for (int r = 0; r < rows; r++) {
      layer_norm(net->x + (size_t)r * d, p[NORM1_W], p[NORM1_B], d,
                 net->normed + (size_t)r * d);
    }
    linear_rows(net, net->normed, d, rows, l, QKV_W, d, 3 * d, net->qkv,
                3 * d);
    attend(net, batch, tokens, last ? 1 : tokens);
    if (last) {
      // Token 0 of each position only: one row per position, `tokens`
      // rows apart.
      int stride = tokens * d;
      linear_rows(net, net->attended, stride, batch, l, OUT_W, d, d,
                  net->delta, stride);
      for (int n = 0; n < batch; n++) {
        size_t r = (size_t)n * stride;
        float *xr = net->x + r;
        for (int i = 0; i < d; i++) xr[i] += net->delta[r + i];
        layer_norm(xr, p[NORM2_W], p[NORM2_B], d, net->normed + r);
      }
      linear_rows(net, net->normed, stride, batch, l, UP_W, d, 2 * d,
                  net->hidden, 2 * stride);
      for (int n = 0; n < batch; n++) {
        float *hidden = net->hidden + (size_t)n * 2 * stride;
        for (int i = 0; i < 2 * d; i++) hidden[i] = hidden[i] > 0 ? hidden[i] : 0;
      }
      linear_rows(net, net->hidden, 2 * stride, batch, l, DOWN_W, 2 * d, d,
                  net->delta, stride);
      for (int n = 0; n < batch; n++) {
        size_t r = (size_t)n * stride;
        for (int i = 0; i < d; i++) net->x[r + i] += net->delta[r + i];
      }
      continue;
    }
    linear_rows(net, net->attended, d, rows, l, OUT_W, d, d, net->delta, d);
    for (int r = 0; r < rows; r++) {
      float *xr = net->x + (size_t)r * d;
      const float *delta = net->delta + (size_t)r * d;
      for (int i = 0; i < d; i++) xr[i] += delta[i];
      layer_norm(xr, p[NORM2_W], p[NORM2_B], d, net->normed + (size_t)r * d);
    }
    linear_rows(net, net->normed, d, rows, l, UP_W, d, 2 * d, net->hidden,
                2 * d);
    for (int i = 0; i < rows * 2 * d; i++) {
      net->hidden[i] = net->hidden[i] > 0 ? net->hidden[i] : 0;
    }
    linear_rows(net, net->hidden, 2 * d, rows, l, DOWN_W, 2 * d, d,
                net->delta, d);
    for (int i = 0; i < rows * d; i++) net->x[i] += net->delta[i];
  }
  for (int i = 0; i < rows * d; i++) x[i] = net->x[i];
}

// Positions per chunk: a chunk's activations (about 2 KB per token) stay
// in the L2 cache from one product to the next (8: the bf16 path's best,
// the float32 path's as good as 32).
#define CHUNK 8

void tf_encode(void *handle, int batch, int tokens, double *x,
               int all_tokens) {
  tf_net *net = handle;
  int chunk = batch < CHUNK ? batch : CHUNK;
  if (!grow(net, chunk * tokens)) abort();
#if defined(HAVE_AMX)
  // The tile configuration belongs to the thread: set it on every call.
  if (net->mode == MODE_AMX_BF16) configure_tiles();
#endif
  for (int n = 0; n < batch; n += chunk) {
    int size = batch - n < chunk ? batch - n : chunk;
    encode_chunk(net, size, tokens, x + (size_t)n * tokens * net->dim,
                 all_tokens);
  }
#if defined(HAVE_AMX)
  // Released, so the thread's context switches skip the tile state.
  if (net->mode == MODE_AMX_BF16) _tile_release();
#endif
}
