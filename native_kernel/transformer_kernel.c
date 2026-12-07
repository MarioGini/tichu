// Encoder layers of the rank-token value / play transformer
// (lib/agents/nn/value_transformer.dart, rl/value_transformer.py) for the
// headless runner, in float32: a batch of positions per call.
//
// Pre-norm layers: x += out(attention(norm1(x))); x += down(relu(up(norm2(x)))).
// Weights are stored transposed (inputs x outputs), so every product is an
// axpy over the outputs that the compiler vectorizes without reordering
// sums. The tokens' inputs and outputs are doubles (Dart's Float64List).
//
// API (all sizes in floats):
//   tf_new(dim, heads, layers)          -> handle
//   tf_param(handle, layer, which)      -> buffer to fill (see PARAMS)
//   tf_encode(handle, batch, tokens, x, all_tokens)
//     x: batch * tokens * dim doubles, updated in place; without
//     all_tokens the last layer updates token 0 of each position only.
#include <math.h>
#include <stdlib.h>
#include <string.h>

enum {
  NORM1_W, NORM1_B, QKV_W, QKV_B, OUT_W, OUT_B,
  NORM2_W, NORM2_B, UP_W, UP_B, DOWN_W, DOWN_B, PARAMS
};

typedef struct {
  int dim, heads, layers;
  float **params;  // layers * PARAMS
  // Scratch, grown to the largest batch * tokens seen.
  int capacity;
  float *x, *normed, *qkv, *attended, *hidden, *delta;
} tf_net;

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
      net->params[l * PARAMS + p] = calloc(param_size(dim, p), sizeof(float));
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
    *buffers[i] = malloc((size_t)rows * widths[i] * sizeof(float));
    if (!*buffers[i]) return 0;
  }
  net->capacity = rows;
  return 1;
}

static void layer_norm(const float *x, const float *w, const float *b,
                       int dim, float *out) {
  float mean = 0;
  for (int i = 0; i < dim; i++) mean += x[i];
  mean /= dim;
  float variance = 0;
  for (int i = 0; i < dim; i++) {
    float d = x[i] - mean;
    variance += d * d;
  }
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
    if (xi == 0.0f) continue;
    const float *row = wt + (size_t)i * outputs;
    for (int o = 0; o < outputs; o++) out[o] += xi * row[o];
  }
}

// y[r] = W x[r] + b for rows r < n (x and y rows `xs` and `ys` floats
// apart): blocks of 4 rows share each loaded weight row.
static void linear_rows(const float *x, int xs, int n, const float *wt,
                        const float *b, int inputs, int outputs, float *y,
                        int ys) {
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

void tf_encode(void *handle, int batch, int tokens, double *x,
               int all_tokens) {
  tf_net *net = handle;
  int d = net->dim, heads = net->heads, width = d / heads;
  int rows = batch * tokens;
  if (!grow(net, rows)) abort();
  for (int i = 0; i < rows * d; i++) net->x[i] = (float)x[i];
  float scaling = 1.0f / sqrtf((float)width);
  float weights[64];  // tokens per position (19 here)
  if (tokens > 64) abort();
  for (int l = 0; l < net->layers; l++) {
    float **p = net->params + l * PARAMS;
    int last = !all_tokens && l == net->layers - 1;
    for (int r = 0; r < rows; r++) {
      layer_norm(net->x + (size_t)r * d, p[NORM1_W], p[NORM1_B], d,
                 net->normed + (size_t)r * d);
    }
    linear_rows(net->normed, d, rows, p[QKV_W], p[QKV_B], d, 3 * d, net->qkv,
                3 * d);
    int queries = last ? 1 : tokens;
    for (int n = 0; n < batch; n++) {
      const float *qkv = net->qkv + (size_t)n * tokens * 3 * d;
      for (int t = 0; t < queries; t++) {
        const float *q = qkv + (size_t)t * 3 * d;
        float *attended = net->attended + ((size_t)n * tokens + t) * d;
        for (int h = 0; h < heads; h++) {
          int from = h * width;
          float top = -INFINITY;
          for (int u = 0; u < tokens; u++) {
            const float *k = qkv + (size_t)u * 3 * d + d;
            float dot = 0;
            for (int i = 0; i < width; i++) dot += q[from + i] * k[from + i];
            weights[u] = dot * scaling;
            if (weights[u] > top) top = weights[u];
          }
          float z = 0;
          for (int u = 0; u < tokens; u++) {
            weights[u] = expf(weights[u] - top);
            z += weights[u];
          }
          float *a = attended + from;
          for (int i = 0; i < width; i++) a[i] = 0;
          for (int u = 0; u < tokens; u++) {
            const float *v = qkv + (size_t)u * 3 * d + 2 * d + from;
            float wu = weights[u] / z;
            for (int i = 0; i < width; i++) a[i] += wu * v[i];
          }
        }
      }
    }
    if (last) {
      // Token 0 of each position only: one row per position.
      for (int n = 0; n < batch; n++) {
        size_t r = (size_t)n * tokens;
        float *xr = net->x + r * d;
        float *delta = net->delta + r * d;
        linear(net->attended + r * d, p[OUT_W], p[OUT_B], d, d, delta);
        for (int i = 0; i < d; i++) xr[i] += delta[i];
        layer_norm(xr, p[NORM2_W], p[NORM2_B], d, net->normed + r * d);
        float *hidden = net->hidden + r * 2 * d;
        linear(net->normed + r * d, p[UP_W], p[UP_B], d, 2 * d, hidden);
        for (int i = 0; i < 2 * d; i++) hidden[i] = hidden[i] > 0 ? hidden[i] : 0;
        linear(hidden, p[DOWN_W], p[DOWN_B], 2 * d, d, delta);
        for (int i = 0; i < d; i++) xr[i] += delta[i];
      }
      continue;
    }
    linear_rows(net->attended, d, rows, p[OUT_W], p[OUT_B], d, d, net->delta,
                d);
    for (int r = 0; r < rows; r++) {
      float *xr = net->x + (size_t)r * d;
      const float *delta = net->delta + (size_t)r * d;
      for (int i = 0; i < d; i++) xr[i] += delta[i];
      layer_norm(xr, p[NORM2_W], p[NORM2_B], d, net->normed + (size_t)r * d);
    }
    linear_rows(net->normed, d, rows, p[UP_W], p[UP_B], d, 2 * d, net->hidden,
                2 * d);
    for (int i = 0; i < rows * 2 * d; i++) {
      net->hidden[i] = net->hidden[i] > 0 ? net->hidden[i] : 0;
    }
    linear_rows(net->hidden, 2 * d, rows, p[DOWN_W], p[DOWN_B], 2 * d, d,
                net->delta, d);
    for (int i = 0; i < rows * d; i++) net->x[i] += net->delta[i];
  }
  for (int i = 0; i < rows * d; i++) x[i] = net->x[i];
}
