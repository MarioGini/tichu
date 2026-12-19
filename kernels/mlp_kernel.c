// Prefix scorer of the play net: the same computation as
// MlpSimdPrefixScorer (lib/agents/nn/mlp.dart), on the target's widest
// vectors. One source, two builds:
//   kernels/build_native.sh  headless runner (AVX2 / AVX-512);
//                            Dart: lib/headless/native_mlp_kernel.dart
//   kernels/build_web.sh     web app (wasm SIMD128, with web/libc.c);
//                            Dart: lib/agents/nn/wasm_mlp_kernel_web.dart
//
// Exactness: every output receives bias + w_i * x_i over its non-zero
// inputs in increasing order, one float32 multiply and one float32 add at a
// time (build with -ffp-contract=off: no fused multiply-add), so scores are
// bit for bit those of the Dart scorer and runs replay identically. Only
// the web's relaxed-SIMD build fuses them (MADD).
//
// Layout per layer l (in -> out units), as Mlp.simdWeightLayout: weights
// column-major, every input row padded to stride(l) = 4 * ceil(out / 4)
// floats: w[l][i * stride(l) + j].
#include <stdlib.h>
#include <string.h>

#define MAX_LAYERS 8

// Vectors of VW floats (the widest the target has) and of 4 floats. Rows
// start at multiples of 4 floats of 64-byte aligned blocks, so 16-byte
// alignment is all a load may assume.
#if defined(__AVX512F__)
#define VW 16
#elif defined(__AVX__)
#define VW 8
#else
#define VW 4
#endif
typedef float vw __attribute__((vector_size(VW * 4), aligned(16)));
typedef float v4 __attribute__((vector_size(16), aligned(16)));

// a + b * c: one fused instruction in the relaxed-SIMD web build (not bit
// for bit), a multiply and an add everywhere else.
#if defined(__wasm_relaxed_simd__)
#include <wasm_simd128.h>
#define MADD(a, b, c) \
  ((v4)wasm_f32x4_relaxed_madd((v128_t)(b), (v128_t)(c), (v128_t)(a)))
#else
#define MADD(a, b, c) ((a) + (b) * (c))
#endif

// Actions scored together by tk_score_all (each weight vector is loaded
// once for all of them), and vectors per block and action.
#if defined(__wasm__)
#define BATCH 2  // the fastest in V8 (kernels/web/check_mlp.mjs)
#define BV 4
#elif VW == 16
#define BATCH 4
#define BV 4  // 16 accumulators of 32 registers
#else
#define BATCH 4
#define BV 2  // 8 accumulators of 16 registers
#endif

typedef struct {
  int layers;  // linear layers
  int sizes[MAX_LAYERS + 1];
  int stride[MAX_LAYERS];  // padded outputs per layer
  float *w[MAX_LAYERS];
  float *b[MAX_LAYERS];
  float *act[MAX_LAYERS];  // layer outputs of the action being scored
  int *rows;               // non-zero inputs: weight row offsets
  float *xs;               // ... and their values
  float *bact[BATCH][MAX_LAYERS];  // layer outputs of a batch of actions
  float *bxs;                  // per non-zero input, its value per action
} Net;

static void *zalloc(size_t bytes) {
  void *p = aligned_alloc(64, (bytes + 63) / 64 * 64);
  if (p) memset(p, 0, (bytes + 63) / 64 * 64);
  return p;
}

// A net with layers + 1 sizes (inputs first); its weights and biases are
// written by Dart through tk_net_weights / tk_net_bias. Never freed: the
// nets live as long as the process.
Net *tk_net_new(int layers, const int *sizes) {
  if (layers < 1 || layers > MAX_LAYERS) return 0;
  Net *n = zalloc(sizeof(Net));
  if (!n) return 0;
  n->layers = layers;
  int widest = 0;
  for (int l = 0; l <= layers; l++) {
    n->sizes[l] = sizes[l];
    if (sizes[l] > widest) widest = sizes[l];
  }
  for (int l = 0; l < layers; l++) {
    int s = (sizes[l + 1] + 3) / 4 * 4;
    n->stride[l] = s;
    n->w[l] = zalloc((size_t)sizes[l] * s * sizeof(float));
    n->b[l] = zalloc((size_t)s * sizeof(float));
    n->act[l] = zalloc((size_t)s * sizeof(float));
  }
  for (int b = 0; b < BATCH; b++)
    for (int l = 0; l < layers; l++)
      n->bact[b][l] = zalloc((size_t)n->stride[l] * sizeof(float));
  n->bxs = zalloc((size_t)widest * BATCH * sizeof(float));
  n->rows = zalloc((size_t)widest * sizeof(int));
  n->xs = zalloc((size_t)widest * sizeof(float));
  return n;
}

// Zeroed, 64-byte aligned native memory for the Dart scorers' buffers.
void *tk_alloc(int bytes) { return zalloc((size_t)bytes); }

float *tk_net_weights(Net *n, int l) { return n->w[l]; }

float *tk_net_bias(Net *n, int l) { return n->b[l]; }

// out[j] = init[j] + sum_k w[rows[k] + j] * xs[k], k in increasing order:
// blocks of four vectors stay in registers while the inputs are added.
// Explicit vectors: left to itself, GCC unrolls k and scalarizes j.
static void accumulate(float *restrict out, const float *restrict init,
                       const float *restrict w, const int *restrict rows,
                       const float *restrict xs, int n, int len) {
  int j = 0;
  for (; j + 4 * VW <= len; j += 4 * VW) {
    vw a0 = *(const vw *)(init + j);
    vw a1 = *(const vw *)(init + j + VW);
    vw a2 = *(const vw *)(init + j + 2 * VW);
    vw a3 = *(const vw *)(init + j + 3 * VW);
    for (int k = 0; k < n; k++) {
      const vw x = (vw){0} + xs[k];
      const float *r = w + rows[k] + j;
      a0 = MADD(a0, *(const vw *)r, x);
      a1 = MADD(a1, *(const vw *)(r + VW), x);
      a2 = MADD(a2, *(const vw *)(r + 2 * VW), x);
      a3 = MADD(a3, *(const vw *)(r + 3 * VW), x);
    }
    *(vw *)(out + j) = a0;
    *(vw *)(out + j + VW) = a1;
    *(vw *)(out + j + 2 * VW) = a2;
    *(vw *)(out + j + 3 * VW) = a3;
  }
  for (; j + VW <= len; j += VW) {
    vw a = *(const vw *)(init + j);
    for (int k = 0; k < n; k++) {
      a = MADD(a, *(const vw *)(w + rows[k] + j), (vw){0} + xs[k]);
    }
    *(vw *)(out + j) = a;
  }
  for (; j + 4 <= len; j += 4) {
    v4 a = *(const v4 *)(init + j);
    for (int k = 0; k < n; k++) {
      a = MADD(a, *(const v4 *)(w + rows[k] + j), (v4){0} + xs[k]);
    }
    *(v4 *)(out + j) = a;
  }
}

// accumulate for BATCH actions from the same init (a bias):
// out[b][j] = init[j] + sum_k w[rows[k] + j] * xs[k * BATCH + b].
static void accumulate4(float *restrict *out, const float *restrict init,
                        const float *restrict w, const int *restrict rows,
                        const float *restrict xs, int n, int len) {
  int j = 0;
  for (; j + BV * VW <= len; j += BV * VW) {
    vw a[BATCH][BV];
    for (int b = 0; b < BATCH; b++)
      for (int v = 0; v < BV; v++) a[b][v] = *(const vw *)(init + j + v * VW);
    for (int k = 0; k < n; k++) {
      const float *r = w + rows[k] + j;
      vw wv[BV];
      for (int v = 0; v < BV; v++) wv[v] = *(const vw *)(r + v * VW);
      for (int b = 0; b < BATCH; b++) {
        const vw x = (vw){0} + xs[k * BATCH + b];
        for (int v = 0; v < BV; v++) a[b][v] = MADD(a[b][v], wv[v], x);
      }
    }
    for (int b = 0; b < BATCH; b++)
      for (int v = 0; v < BV; v++) *(vw *)(out[b] + j + v * VW) = a[b][v];
  }
  for (; j + 4 <= len; j += 4) {
    v4 a[BATCH];
    for (int b = 0; b < BATCH; b++) a[b] = *(const v4 *)(init + j);
    for (int k = 0; k < n; k++) {
      const v4 wv = *(const v4 *)(w + rows[k] + j);
      for (int b = 0; b < BATCH; b++)
        a[b] = MADD(a[b], wv, (v4){0} + xs[k * BATCH + b]);
    }
    for (int b = 0; b < BATCH; b++) *(v4 *)(out[b] + j) = a[b];
  }
}

// Layer-0 contribution of the prefix (the first prefix_len inputs) into
// base (stride(0) floats, owned by the caller's scorer).
void tk_set_prefix(Net *n, const double *prefix, int prefix_len,
                   float *base) {
  int s = n->stride[0];
  int k = 0;
  for (int i = 0; i < prefix_len; i++) {
    float x = (float)prefix[i];
    if (prefix[i] == 0) continue;
    n->rows[k] = i * s;
    n->xs[k] = x;
    k++;
  }
  accumulate(base, n->b[0], n->w[0], n->rows, n->xs, k, s);
}

// Layer-0 output of one suffix (inputs prefix_len + i) into act.
static void layer0(Net *n, const float *base, int prefix_len,
                   const double *suffix, int suffix_len, float *act) {
  int s0 = n->stride[0];
  int k = 0;
  // Branch-free collection of the non-zero inputs (each slot is written,
  // and kept only when the input counts).
  for (int i = 0; i < suffix_len; i++) {
    n->rows[k] = (prefix_len + i) * s0;
    n->xs[k] = (float)suffix[i];
    k += suffix[i] != 0;
  }
  accumulate(act, base, n->w[0], n->rows, n->xs, k, s0);
}

// Output (first unit) of every one of count suffixes, each suffix_len
// inputs (prefix_len + i) read from suffixes[a * suffix_len + i], after
// the prefix whose contribution is in base.
//
// Groups of BATCH actions share the layers after the first: they run over
// the inputs active in any action of the group, and an action whose input
// is inactive adds w * 0, which leaves its sum as it was (up to the sign
// of an exact zero, which the ReLU treats alike).
void tk_score_all(Net *n, const float *base, int prefix_len,
                  const double *suffixes, int suffix_len, int count,
                  double *out) {
  int a = 0;
  for (; a + BATCH <= count; a += BATCH) {
    for (int b = 0; b < BATCH; b++) {
      layer0(n, base, prefix_len, suffixes + (size_t)(a + b) * suffix_len,
             suffix_len, n->bact[b][0]);
    }
    for (int l = 1; l < n->layers; l++) {
      int next = n->stride[l];
      int in_len = n->sizes[l];
      int k = 0;
      for (int i = 0; i < in_len; i++) {
        int any = 0;
        for (int b = 0; b < BATCH; b++) {
          float x = n->bact[b][l - 1][i];
          int on = !(x <= 0);  // ReLU, as the Dart scorer's x <= 0 skip
          n->bxs[k * BATCH + b] = on ? x : 0.0f;
          any |= on;
        }
        n->rows[k] = i * next;
        k += any;
      }
      float *outs[BATCH];
      for (int b = 0; b < BATCH; b++) outs[b] = n->bact[b][l];
      accumulate4(outs, n->b[l], n->w[l], n->rows, n->bxs, k, next);
    }
    for (int b = 0; b < BATCH; b++) out[a + b] = n->bact[b][n->layers - 1][0];
  }
  for (; a < count; a++) {
    layer0(n, base, prefix_len, suffixes + (size_t)a * suffix_len,
           suffix_len, n->act[0]);
    for (int l = 1; l < n->layers; l++) {
      const float *cur = n->act[l - 1];
      int next = n->stride[l];
      int in_len = n->sizes[l];
      int k = 0;
      for (int i = 0; i < in_len; i++) {
        float x = cur[i];
        n->rows[k] = i * next;
        n->xs[k] = x;
        k += !(x <= 0);  // ReLU, as the Dart scorer's x <= 0 skip
      }
      accumulate(n->act[l], n->b[l], n->w[l], n->rows, n->xs, k, next);
    }
    out[a] = n->act[n->layers - 1][0];
  }
}

// ── Float64 column scorer (the schupf net's candidate passes) ──────────
//
// The same sums as Mlp.addFirstLayerColumn + Mlp.predictFromFirstLayer
// (lib/agents/nn/mlp.dart) in float64: every candidate starts from the
// shared first-layer pre-activation, adds its weight columns in order, and
// every later output is bias + w_i * relu(x_i) over the active inputs in
// increasing order. Layout as Mlp.columnMajorWeights: [i * out + j].

#define VD (VW / 2)  // doubles per vector
typedef double vd __attribute__((vector_size(VD * 8), aligned(8)));

typedef struct {
  int layers;
  int sizes[MAX_LAYERS + 1];
  double *w[MAX_LAYERS];
  double *b[MAX_LAYERS];
  double *act[BATCH][MAX_LAYERS];
  int *rows;
  double *bxs;
} Net64;

Net64 *tk_net64_new(int layers, const int *sizes) {
  if (layers < 1 || layers > MAX_LAYERS) return 0;
  Net64 *n = zalloc(sizeof(Net64));
  if (!n) return 0;
  n->layers = layers;
  int widest = 0;
  for (int l = 0; l <= layers; l++) {
    n->sizes[l] = sizes[l];
    if (sizes[l] > widest) widest = sizes[l];
  }
  for (int l = 0; l < layers; l++) {
    n->w[l] = zalloc((size_t)sizes[l] * sizes[l + 1] * sizeof(double));
    n->b[l] = zalloc((size_t)sizes[l + 1] * sizeof(double));
    for (int c = 0; c < BATCH; c++)
      n->act[c][l] = zalloc((size_t)sizes[l + 1] * sizeof(double));
  }
  n->rows = zalloc((size_t)widest * sizeof(int));
  n->bxs = zalloc((size_t)widest * BATCH * sizeof(double));
  return n;
}

double *tk_net64_weights(Net64 *n, int l) { return n->w[l]; }

double *tk_net64_bias(Net64 *n, int l) { return n->b[l]; }

// out[c][j] = init[j] + sum_k w[rows[k] + j] * xs[k * BATCH + c] for the
// BATCH candidates, k in increasing order.
static void accumulate64(double *restrict *out, const double *restrict init,
                         const double *restrict w, const int *restrict rows,
                         const double *restrict xs, int n, int len) {
  int j = 0;
  for (; j + 2 * VD <= len; j += 2 * VD) {
    vd a[BATCH][2];
    for (int c = 0; c < BATCH; c++) {
      a[c][0] = *(const vd *)(init + j);
      a[c][1] = *(const vd *)(init + j + VD);
    }
    for (int k = 0; k < n; k++) {
      const double *r = w + rows[k] + j;
      const vd w0 = *(const vd *)r, w1 = *(const vd *)(r + VD);
      for (int c = 0; c < BATCH; c++) {
        const vd x = (vd){0} + xs[k * BATCH + c];
        a[c][0] = a[c][0] + w0 * x;
        a[c][1] = a[c][1] + w1 * x;
      }
    }
    for (int c = 0; c < BATCH; c++) {
      *(vd *)(out[c] + j) = a[c][0];
      *(vd *)(out[c] + j + VD) = a[c][1];
    }
  }
  for (; j < len; j++) {
    double a[BATCH];
    for (int c = 0; c < BATCH; c++) a[c] = init[j];
    for (int k = 0; k < n; k++) {
      const double wv = w[rows[k] + j];
      for (int c = 0; c < BATCH; c++) a[c] = a[c] + wv * xs[k * BATCH + c];
    }
    for (int c = 0; c < BATCH; c++) out[c][j] = a[c];
  }
}

// out[c] = the net's output for pre (the first layer's pre-activation,
// sizes[1] values) plus the first-layer weight columns
// columns[c * per + t], t = 0 .. per - 1 in order, for c < count.
// Candidates go BATCH at a time over the union of their active inputs (an
// inactive input adds w * 0: no change, as in tk_score_all); a short last
// batch repeats its last candidate.
void tk_columns_score(Net64 *n, const double *pre, const int *columns,
                      int per, int count, double *out) {
  int h = n->sizes[1];
  for (int a = 0; a < count; a += BATCH) {
    for (int c = 0; c < BATCH; c++) {
      int cand = a + c < count ? a + c : count - 1;
      double *act = n->act[c][0];
      for (int j = 0; j < h; j++) act[j] = pre[j];
      for (int t = 0; t < per; t++) {
        const double *col = n->w[0] + (size_t)columns[cand * per + t] * h;
        for (int j = 0; j < h; j++) act[j] = act[j] + col[j];
      }
    }
    for (int l = 1; l < n->layers; l++) {
      int next = n->sizes[l + 1];
      int in_len = n->sizes[l];
      int k = 0;
      for (int i = 0; i < in_len; i++) {
        int any = 0;
        for (int c = 0; c < BATCH; c++) {
          double x = n->act[c][l - 1][i];
          int on = !(x <= 0);  // ReLU, as Mlp.predictFromFirstLayer
          n->bxs[k * BATCH + c] = on ? x : 0.0;
          any |= on;
        }
        n->rows[k] = i * next;
        k += any;
      }
      double *outs[BATCH];
      for (int c = 0; c < BATCH; c++) outs[c] = n->act[c][l];
      accumulate64(outs, n->b[l], n->w[l], n->rows, n->bxs, k, next);
    }
    for (int c = 0; c < BATCH && a + c < count; c++)
      out[a + c] = n->act[c][n->layers - 1][0];
  }
}
