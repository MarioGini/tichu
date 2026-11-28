// Prefix scorer of the play net for the headless runner (Linux, x86-64):
// the same computation as MlpSimdPrefixScorer (lib/agents/nn/mlp.dart),
// with the compiler's widest vectors (AVX2 / AVX-512 with -march=native)
// instead of Dart's 4-wide Float32x4. Build: native_kernel/build.sh; Dart
// side: lib/headless/native_mlp_kernel.dart.
//
// Exactness: every output receives bias + w_i * x_i over its non-zero
// inputs in increasing order, one float32 multiply and one float32 add at a
// time (build with -ffp-contract=off: no fused multiply-add), so scores are
// bit for bit those of the Dart scorer and runs replay identically.
//
// Layout per layer l (in -> out units), as Mlp.simdWeightLayout: weights
// column-major, every input row padded to stride(l) = 4 * ceil(out / 4)
// floats: w[l][i * stride(l) + j].
#include <stdlib.h>
#include <string.h>

#define MAX_LAYERS 8

typedef struct {
  int layers;  // linear layers
  int sizes[MAX_LAYERS + 1];
  int stride[MAX_LAYERS];  // padded outputs per layer
  float *w[MAX_LAYERS];
  float *b[MAX_LAYERS];
  float *act[MAX_LAYERS];  // layer outputs of the action being scored
  int *rows;               // non-zero inputs: weight row offsets
  float *xs;               // ... and their values
  float *bact[4][MAX_LAYERS];  // layer outputs of a batch of actions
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
  for (int b = 0; b < 4; b++)
    for (int l = 0; l < layers; l++)
      n->bact[b][l] = zalloc((size_t)n->stride[l] * sizeof(float));
  n->bxs = zalloc((size_t)widest * 4 * sizeof(float));
  n->rows = zalloc((size_t)widest * sizeof(int));
  n->xs = zalloc((size_t)widest * sizeof(float));
  return n;
}

// Zeroed, 64-byte aligned native memory for the Dart scorers' buffers.
void *tk_alloc(int bytes) { return zalloc((size_t)bytes); }

float *tk_net_weights(Net *n, int l) { return n->w[l]; }

float *tk_net_bias(Net *n, int l) { return n->b[l]; }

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
      a0 = a0 + *(const vw *)r * x;
      a1 = a1 + *(const vw *)(r + VW) * x;
      a2 = a2 + *(const vw *)(r + 2 * VW) * x;
      a3 = a3 + *(const vw *)(r + 3 * VW) * x;
    }
    *(vw *)(out + j) = a0;
    *(vw *)(out + j + VW) = a1;
    *(vw *)(out + j + 2 * VW) = a2;
    *(vw *)(out + j + 3 * VW) = a3;
  }
  for (; j + VW <= len; j += VW) {
    vw a = *(const vw *)(init + j);
    for (int k = 0; k < n; k++) {
      a = a + *(const vw *)(w + rows[k] + j) * ((vw){0} + xs[k]);
    }
    *(vw *)(out + j) = a;
  }
  for (; j + 4 <= len; j += 4) {
    v4 a = *(const v4 *)(init + j);
    for (int k = 0; k < n; k++) {
      a = a + *(const v4 *)(w + rows[k] + j) * ((v4){0} + xs[k]);
    }
    *(v4 *)(out + j) = a;
  }
}

// Actions scored together by tk_score_all: each weight vector is loaded
// once for all of them.
#define BATCH 4
#if VW == 16
#define BV 4  // vectors per block and action: 16 accumulators of 32 registers
#else
#define BV 2  // 8 accumulators of 16 registers
#endif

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
        for (int v = 0; v < BV; v++) a[b][v] = a[b][v] + wv[v] * x;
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
        a[b] = a[b] + wv * ((v4){0} + xs[k * BATCH + b]);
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
