// The state part of a deep play net (PlayTrunk, lib/agents/nn/play_trunk.dart)
// for the headless runner (lib/headless/native_trunk_kernel.dart): the input
// layer over the non-zero inputs, then per block h += b(relu(a(norm(h)))).
// With AVX-512 BF16 the blocks' products are in bf16 (half the memory to
// read, which is what bounds them), else in float32.
#include <math.h>
#include <stdlib.h>
#include <string.h>

#if defined(__AVX512BF16__) && defined(__AVX512F__)
#include <immintrin.h>
#define TRUNK_BF16 1
#endif

#define LANES 32  // values per step of a product; rows are padded to it

typedef struct {
  int out, in, stride;
  float *w;  // out x stride
  float *bias;
#ifdef TRUNK_BF16
  __m512bh *w16;
#endif
} Dense;

typedef struct {
  int inputs, dim, hidden, blocks;
  float *columns;  // inputs x dim
  float *bias;
  float *norms;  // per norm: dim scales, dim biases
  Dense *layers;  // per block: up, down
  float *h, *normed, *wide, *step;
} Trunk;

static void *zalloc(size_t bytes) {
  size_t size = (bytes + 63) / 64 * 64;
  void *p = aligned_alloc(64, size);
  if (!p) abort();
  memset(p, 0, size);
  return p;
}

static int padded(int n) { return (n + LANES - 1) / LANES * LANES; }

static void dense_init(Dense *d, int out, int in) {
  d->out = out;
  d->in = in;
  d->stride = padded(in);
  d->w = zalloc((size_t)out * d->stride * sizeof(float));
  d->bias = zalloc((size_t)out * sizeof(float));
}

// A trunk whose weights Dart writes (tk_trunk_*), then tk_trunk_ready.
// Never freed: nets live as long as the process.
Trunk *tk_trunk_new(int inputs, int dim, int hidden, int blocks) {
  Trunk *t = zalloc(sizeof(Trunk));
  t->inputs = inputs;
  t->dim = dim;
  t->hidden = hidden;
  t->blocks = blocks;
  t->columns = zalloc((size_t)inputs * dim * sizeof(float));
  t->bias = zalloc((size_t)dim * sizeof(float));
  t->norms = zalloc((size_t)(blocks + 1) * 2 * dim * sizeof(float));
  t->layers = zalloc((size_t)(2 * blocks + 1) * sizeof(Dense));
  for (int b = 0; b < blocks; b++) {
    dense_init(&t->layers[2 * b], hidden, dim);
    dense_init(&t->layers[2 * b + 1], dim, hidden);
  }
  t->h = zalloc((size_t)padded(dim) * sizeof(float));
  t->normed = zalloc((size_t)padded(dim) * sizeof(float));
  t->wide = zalloc((size_t)padded(hidden) * sizeof(float));
  t->step = zalloc((size_t)padded(dim) * sizeof(float));
  return t;
}

float *tk_trunk_columns(Trunk *t) { return t->columns; }
float *tk_trunk_bias(Trunk *t) { return t->bias; }
float *tk_trunk_norms(Trunk *t) { return t->norms; }
float *tk_trunk_weights(Trunk *t, int layer) { return t->layers[layer].w; }
float *tk_trunk_layer_bias(Trunk *t, int layer) {
  return t->layers[layer].bias;
}
int tk_trunk_stride(Trunk *t, int layer) { return t->layers[layer].stride; }

// Packs the weights Dart wrote.
void tk_trunk_ready(Trunk *t) {
#ifdef TRUNK_BF16
  for (int l = 0; l < 2 * t->blocks; l++) {
    Dense *d = &t->layers[l];
    size_t steps = (size_t)d->out * d->stride / LANES;
    d->w16 = zalloc(steps * sizeof(__m512bh));
    for (size_t k = 0; k < steps; k++) {
      const float *w = d->w + k * LANES;
      d->w16[k] =
          _mm512_cvtne2ps_pbh(_mm512_loadu_ps(w + 16), _mm512_loadu_ps(w));
    }
    free(d->w);
    d->w = 0;
  }
#else
  (void)t;
#endif
}

// out = w x + bias; x is padded with zeros to the stride.
static void dense(const Dense *d, const float *x, float *out) {
  int steps = d->stride / LANES;
#ifdef TRUNK_BF16
  __m512bh x16[steps];
  for (int k = 0; k < steps; k++)
    x16[k] = _mm512_cvtne2ps_pbh(_mm512_loadu_ps(x + k * LANES + 16),
                                 _mm512_loadu_ps(x + k * LANES));
  int o = 0;
  for (; o + 4 <= d->out; o += 4) {
    const __m512bh *r = d->w16 + (size_t)o * steps;
    __m512 a0 = _mm512_setzero_ps(), a1 = a0, a2 = a0, a3 = a0;
    for (int k = 0; k < steps; k++) {
      a0 = _mm512_dpbf16_ps(a0, r[k], x16[k]);
      a1 = _mm512_dpbf16_ps(a1, r[steps + k], x16[k]);
      a2 = _mm512_dpbf16_ps(a2, r[2 * steps + k], x16[k]);
      a3 = _mm512_dpbf16_ps(a3, r[3 * steps + k], x16[k]);
    }
    out[o] = d->bias[o] + _mm512_reduce_add_ps(a0);
    out[o + 1] = d->bias[o + 1] + _mm512_reduce_add_ps(a1);
    out[o + 2] = d->bias[o + 2] + _mm512_reduce_add_ps(a2);
    out[o + 3] = d->bias[o + 3] + _mm512_reduce_add_ps(a3);
  }
  for (; o < d->out; o++) {
    const __m512bh *r = d->w16 + (size_t)o * steps;
    __m512 a = _mm512_setzero_ps();
    for (int k = 0; k < steps; k++) a = _mm512_dpbf16_ps(a, r[k], x16[k]);
    out[o] = d->bias[o] + _mm512_reduce_add_ps(a);
  }
#else
  for (int o = 0; o < d->out; o++) {
    const float *r = d->w + (size_t)o * d->stride;
    float a[LANES] = {0};
    for (int k = 0; k < steps; k++)
      for (int v = 0; v < LANES; v++)
        a[v] += r[k * LANES + v] * x[k * LANES + v];
    float sum = d->bias[o];
    for (int v = 0; v < LANES; v++) sum += a[v];
    out[o] = sum;
  }
#endif
}

// Layer norm with the scales and biases at `norm`.
static void layer_norm(const float *x, const float *norm, int n, float *out) {
  float sum[16] = {0}, squares[16] = {0};
  int i = 0;
  for (; i + 16 <= n; i += 16)
    for (int v = 0; v < 16; v++) sum[v] += x[i + v];
  for (; i < n; i++) sum[0] += x[i];
  float mean = 0;
  for (int v = 0; v < 16; v++) mean += sum[v];
  mean /= (float)n;
  for (i = 0; i + 16 <= n; i += 16)
    for (int v = 0; v < 16; v++) {
      float d = x[i + v] - mean;
      squares[v] += d * d;
    }
  for (; i < n; i++) squares[0] += (x[i] - mean) * (x[i] - mean);
  float variance = 0;
  for (int v = 0; v < 16; v++) variance += squares[v];
  float inv = 1.0f / sqrtf(variance / (float)n + 1e-5f);
  for (i = 0; i < n; i++) out[i] = (x[i] - mean) * inv * norm[i] + norm[n + i];
}

// The trunk's dim outputs for its inputs (mostly zeros).
void tk_trunk_run(Trunk *t, const double *inputs, double *out) {
  int dim = t->dim;
  float *restrict h = t->h;
  memcpy(h, t->bias, (size_t)dim * sizeof(float));
  for (int i = 0; i < t->inputs; i++) {
    if (inputs[i] == 0) continue;
    const float x = (float)inputs[i];
    const float *restrict column = t->columns + (size_t)i * dim;
    for (int j = 0; j < dim; j++) h[j] += x * column[j];
  }
  for (int b = 0; b < t->blocks; b++) {
    layer_norm(h, t->norms + (size_t)b * 2 * dim, dim, t->normed);
    dense(&t->layers[2 * b], t->normed, t->wide);
    for (int j = 0; j < t->hidden; j++)
      t->wide[j] = t->wide[j] > 0 ? t->wide[j] : 0;
    dense(&t->layers[2 * b + 1], t->wide, t->step);
    for (int j = 0; j < dim; j++) h[j] += t->step[j];
  }
  layer_norm(h, t->norms + (size_t)t->blocks * 2 * dim, dim, t->normed);
  for (int j = 0; j < dim; j++) out[j] = t->normed[j];
}
