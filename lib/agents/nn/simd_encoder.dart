// The transformer's encoder layers in float32 SIMD (Float32x4: SSE / NEON
// natively), the Dart layers of the app's value and play transformers.
import 'dart:math';
import 'dart:typed_data';

import 'package:tichu/agents/nn/safetensors.dart';
import 'package:tichu/agents/nn/value_transformer.dart';

/// Pre-norm encoder layers (`x += out(attention(norm1(x)));
/// x += down(relu(up(norm2(x))))`) in float32 lanes of 4, a position's
/// tokens packed in one buffer.
///
/// The products hold six tokens' partial sums of eight outputs in
/// registers while the inputs stream through; each input arrives already
/// splatted to four lanes, so the inner loop is loads, multiplies and adds
/// only (about 3x `SimdLinear`, 4.7 to 14 GMAC/s on one x64 core). Each
/// output sums its inputs in order, whatever block its token falls in.
class SimdTokenEncoder implements TokenEncoder {
  final int dim;
  final int heads;
  final List<_SimdLayer> _layers;
  final _SimdScratch _scratch;

  SimdTokenEncoder._(this.dim, this.heads, this._layers)
    : _scratch = _SimdScratch(dim);

  /// Whether a net of [dim] and [heads] fits the lanes: outputs in blocks
  /// of 8 and each head's width in whole lanes.
  static bool fits(int dim, int heads) =>
      dim % 8 == 0 && dim % heads == 0 && (dim ~/ heads) % 4 == 0;

  /// The encoder layers in [file] (tensors `${prefix}encoder.layers.N.*`),
  /// for a net that [fits].
  factory SimdTokenEncoder.read(
    Safetensors file,
    String prefix, {
    required int dim,
    required int heads,
    required int layers,
  }) {
    if (!fits(dim, heads)) {
      throw ArgumentError('dim $dim / heads $heads do not fit the lanes');
    }
    _SimdMatrix matrix(String name, int outputs, int inputs) => _SimdMatrix(
      file.tensor('$prefix$name.weight', [outputs, inputs]),
      file.tensor('$prefix$name.bias', [outputs]),
      inputs,
      0,
      outputs,
    );
    _SimdNorm norm(String name) => _SimdNorm(
      file.tensor('$prefix$name.weight', [dim]),
      file.tensor('$prefix$name.bias', [dim]),
    );
    return SimdTokenEncoder._(dim, heads, [
      for (var i = 0; i < layers; i++)
        () {
          final at = '${prefix}encoder.layers.$i';
          final inWeight = file.tensor('$at.self_attn.in_proj_weight', [
            3 * dim,
            dim,
          ]);
          final inBias = file.tensor('$at.self_attn.in_proj_bias', [3 * dim]);
          return _SimdLayer(
            norm1: norm('encoder.layers.$i.norm1'),
            query: _SimdMatrix(inWeight, inBias, dim, 0, dim),
            keyValue: _SimdMatrix(inWeight, inBias, dim, dim, 2 * dim),
            out: matrix('encoder.layers.$i.self_attn.out_proj', dim, dim),
            norm2: norm('encoder.layers.$i.norm2'),
            up: matrix('encoder.layers.$i.linear1', 2 * dim, dim),
            down: matrix('encoder.layers.$i.linear2', dim, 2 * dim),
          );
        }(),
    ]);
  }

  @override
  void encode(List<Float64List> x, {required bool allTokens}) {
    final n = x.length;
    final lanes = dim ~/ 4;
    final s = _scratch..grow(n);
    final state = s.state;
    for (var t = 0; t < n; t++) {
      final row = x[t];
      for (var j = 0; j < lanes; j++) {
        state[t * lanes + j] = Float32x4(
          row[4 * j],
          row[4 * j + 1],
          row[4 * j + 2],
          row[4 * j + 3],
        );
      }
    }
    for (var i = 0; i < _layers.length; i++) {
      final last = !allTokens && i == _layers.length - 1;
      _layers[i].apply(s, n, heads, queries: last ? 1 : n);
    }
    for (var t = 0; t < (allTokens ? n : 1); t++) {
      final row = x[t];
      for (var j = 0; j < lanes; j++) {
        final v = state[t * lanes + j];
        row[4 * j] = v.x;
        row[4 * j + 1] = v.y;
        row[4 * j + 2] = v.z;
        row[4 * j + 3] = v.w;
      }
    }
  }

  @override
  void encodeAll(List<List<Float64List>> positions, {required bool allTokens}) {
    for (final x in positions) {
      encode(x, allTokens: allTokens);
    }
  }
}

/// The encoder's buffers, grown to the most tokens seen; every one is
/// written before it is read.
class _SimdScratch {
  final int dim;
  int _rows = 0;

  /// The tokens (rows of dim / 4 lanes).
  Float32x4List state = Float32x4List(0);

  /// A product's inputs, each value splatted to 4 lanes (rows of up to
  /// 2 * dim).
  Float32x4List splat = Float32x4List(0);
  Float32x4List queries = Float32x4List(0);
  Float32x4List keyValues = Float32x4List(0);
  Float32x4List updated = Float32x4List(0);
  Float32x4List hidden = Float32x4List(0);
  Float32x4List delta = Float32x4List(0);
  Float64List weights = Float64List(0);

  /// The attention weights, each splatted to 4 lanes.
  Float32x4List shares = Float32x4List(0);

  _SimdScratch(this.dim);

  void grow(int rows) {
    if (rows <= _rows) return;
    final lanes = dim ~/ 4;
    state = Float32x4List(rows * lanes);
    splat = Float32x4List(rows * 2 * dim);
    queries = Float32x4List(rows * lanes);
    keyValues = Float32x4List(rows * 2 * lanes);
    updated = Float32x4List(rows * lanes);
    hidden = Float32x4List(rows * 2 * lanes);
    delta = Float32x4List(rows * lanes);
    weights = Float64List(rows);
    shares = Float32x4List(rows);
    _rows = rows;
  }
}

/// A pre-norm encoder layer on [_SimdScratch.state].
class _SimdLayer {
  final _SimdNorm norm1;
  final _SimdMatrix query;
  final _SimdMatrix keyValue;
  final _SimdMatrix out;
  final _SimdNorm norm2;
  final _SimdMatrix up;
  final _SimdMatrix down;

  _SimdLayer({
    required this.norm1,
    required this.query,
    required this.keyValue,
    required this.out,
    required this.norm2,
    required this.up,
    required this.down,
  });

  /// Updates the [n] tokens of [s]; only the first [queries] attend and go
  /// through the feed-forward (the last layer of a value net: token 0).
  void apply(_SimdScratch s, int n, int heads, {required int queries}) {
    final dim = s.dim;
    final lanes = dim ~/ 4;
    final state = s.state;
    final splat = s.splat;
    for (var t = 0; t < n; t++) {
      norm1.apply(state, t * lanes, splat, t * dim);
    }
    query.apply(splat, s.queries, queries);
    keyValue.apply(splat, s.keyValues, n);
    _attend(s, n, heads, queries);
    out.apply(splat, s.delta, queries);
    final updated = s.updated;
    final delta = s.delta;
    for (var t = 0; t < queries; t++) {
      for (var j = t * lanes; j < (t + 1) * lanes; j++) {
        updated[j] = state[j] + delta[j];
      }
      norm2.apply(updated, t * lanes, splat, t * dim);
    }
    up.apply(splat, s.hidden, queries);
    final hidden = s.hidden;
    final zero = Float32x4.zero();
    for (var j = 0; j < queries * 2 * lanes; j++) {
      _splatInto(hidden[j].max(zero), splat, 4 * j);
    }
    down.apply(splat, delta, queries);
    for (var j = 0; j < queries * lanes; j++) {
      state[j] = updated[j] + delta[j];
    }
  }

  /// Each query's attention over the [n] tokens, splatted into
  /// [_SimdScratch.splat] for the output projection.
  void _attend(_SimdScratch s, int n, int heads, int queries) {
    final dim = s.dim;
    final lanes = dim ~/ 4;
    final width = lanes ~/ heads;
    final q = s.queries;
    final kv = s.keyValues;
    final weights = s.weights;
    final shares = s.shares;
    final splat = s.splat;
    final scaling = 1 / sqrt(4 * width);
    for (var t = 0; t < queries; t++) {
      for (var head = 0; head < heads; head++) {
        final from = t * lanes + head * width;
        var top = double.negativeInfinity;
        for (var u = 0; u < n; u++) {
          final k = u * 2 * lanes + head * width;
          var acc = Float32x4.zero();
          for (var j = 0; j < width; j++) {
            acc += q[from + j] * kv[k + j];
          }
          final dot = (acc.x + acc.y + acc.z + acc.w) * scaling;
          weights[u] = dot;
          if (dot > top) top = dot;
        }
        var z = 0.0;
        for (var u = 0; u < n; u++) {
          z += weights[u] = exp(weights[u] - top);
        }
        for (var u = 0; u < n; u++) {
          shares[u] = Float32x4.splat(weights[u] / z);
        }
        final values = lanes + head * width;
        for (var j = 0; j < width; j++) {
          var v = Float32x4.zero();
          for (var u = 0; u < n; u++) {
            v += kv[u * 2 * lanes + values + j] * shares[u];
          }
          _splatInto(v, splat, 4 * (t * lanes + head * width + j));
        }
      }
    }
  }
}

/// The 4 values of [v], each splatted to 4 lanes, at [dst][at..at + 4).
void _splatInto(Float32x4 v, Float32x4List dst, int at) {
  dst[at] = v.shuffle(Float32x4.xxxx);
  dst[at + 1] = v.shuffle(Float32x4.yyyy);
  dst[at + 2] = v.shuffle(Float32x4.zzzz);
  dst[at + 3] = v.shuffle(Float32x4.wwww);
}

/// Layer norm of one token, into splatted inputs.
class _SimdNorm {
  final Float32x4List weight;
  final Float32x4List bias;

  _SimdNorm(Float64List weight, Float64List bias)
    : weight = _lanes(weight),
      bias = _lanes(bias);

  /// The token at [x][from..] normed, splatted into [dst][at..].
  void apply(Float32x4List x, int from, Float32x4List dst, int at) {
    final lanes = weight.length;
    var sum = Float32x4.zero();
    for (var j = 0; j < lanes; j++) {
      sum += x[from + j];
    }
    final mean = Float32x4.splat((sum.x + sum.y + sum.z + sum.w) / (4 * lanes));
    var squares = Float32x4.zero();
    for (var j = 0; j < lanes; j++) {
      final d = x[from + j] - mean;
      squares += d * d;
    }
    final variance =
        (squares.x + squares.y + squares.z + squares.w) / (4 * lanes);
    final inv = Float32x4.splat(1 / sqrt(variance + 1e-5));
    for (var j = 0; j < lanes; j++) {
      _splatInto(
        (x[from + j] - mean) * inv * weight[j] + bias[j],
        dst,
        at + 4 * j,
      );
    }
  }
}

Float32x4List _lanes(Float64List values) {
  final out = Float32x4List(values.length ~/ 4);
  final flat = Float32List.view(out.buffer);
  for (var i = 0; i < values.length; i++) {
    flat[i] = values[i];
  }
  return out;
}

/// Outputs [first, first + count) of a dense layer (`weight`: outputs x
/// inputs, row-major), stored transposed: inputs x (count / 4) lanes.
class _SimdMatrix {
  final Float32x4List _weight;
  final Float32x4List _bias;
  final int inputs;
  final int lanes;

  factory _SimdMatrix(
    Float64List weight,
    Float64List bias,
    int inputs,
    int first,
    int count,
  ) {
    final lanes = count ~/ 4;
    final w = Float32x4List(inputs * lanes);
    final flat = Float32List.view(w.buffer);
    for (var i = 0; i < inputs; i++) {
      for (var o = 0; o < count; o++) {
        flat[i * count + o] = weight[(first + o) * inputs + i];
      }
    }
    return _SimdMatrix._(
      w,
      _lanes(Float64List.sublistView(bias, first, first + count)),
      inputs,
      lanes,
    );
  }

  _SimdMatrix._(this._weight, this._bias, this.inputs, this.lanes);

  /// `out = W x + b` for [rows] rows: [x] holds each row's [inputs] values
  /// splatted (row t at t * inputs), [out] each row's lanes.
  void apply(Float32x4List x, Float32x4List out, int rows) {
    // The blocks read and write without bounds checks: these two bound
    // every index they use.
    if (x.length < rows * inputs || out.length < rows * lanes) {
      throw RangeError('$rows rows do not fit the buffers');
    }
    var t = 0;
    for (; t + 6 <= rows; t += 6) {
      _block6(x, out, t);
    }
    for (; t < rows; t++) {
      _block1(x, out, t);
    }
  }

  @pragma('vm:unsafe:no-bounds-checks')
  void _block6(Float32x4List x, Float32x4List out, int t) {
    final w = _weight;
    final b = _bias;
    final inputs = this.inputs;
    final lanes = this.lanes;
    final x0 = t * inputs;
    final x1 = x0 + inputs;
    final x2 = x1 + inputs;
    final x3 = x2 + inputs;
    final x4 = x3 + inputs;
    final x5 = x4 + inputs;
    for (var l = 0; l < lanes; l += 2) {
      var a0 = b[l];
      var a1 = b[l + 1];
      var b0 = a0;
      var b1 = a1;
      var c0 = a0;
      var c1 = a1;
      var d0 = a0;
      var d1 = a1;
      var e0 = a0;
      var e1 = a1;
      var f0 = a0;
      var f1 = a1;
      var wi = l;
      for (var i = 0; i < inputs; i++, wi += lanes) {
        final w0 = w[wi];
        final w1 = w[wi + 1];
        var v = x[x0 + i];
        a0 += v * w0;
        a1 += v * w1;
        v = x[x1 + i];
        b0 += v * w0;
        b1 += v * w1;
        v = x[x2 + i];
        c0 += v * w0;
        c1 += v * w1;
        v = x[x3 + i];
        d0 += v * w0;
        d1 += v * w1;
        v = x[x4 + i];
        e0 += v * w0;
        e1 += v * w1;
        v = x[x5 + i];
        f0 += v * w0;
        f1 += v * w1;
      }
      final o = t * lanes + l;
      out[o] = a0;
      out[o + 1] = a1;
      out[o + lanes] = b0;
      out[o + lanes + 1] = b1;
      out[o + 2 * lanes] = c0;
      out[o + 2 * lanes + 1] = c1;
      out[o + 3 * lanes] = d0;
      out[o + 3 * lanes + 1] = d1;
      out[o + 4 * lanes] = e0;
      out[o + 4 * lanes + 1] = e1;
      out[o + 5 * lanes] = f0;
      out[o + 5 * lanes + 1] = f1;
    }
  }

  @pragma('vm:unsafe:no-bounds-checks')
  void _block1(Float32x4List x, Float32x4List out, int t) {
    final w = _weight;
    final b = _bias;
    final inputs = this.inputs;
    final lanes = this.lanes;
    final x0 = t * inputs;
    for (var l = 0; l < lanes; l += 2) {
      var a0 = b[l];
      var a1 = b[l + 1];
      var wi = l;
      for (var i = 0; i < inputs; i++, wi += lanes) {
        final v = x[x0 + i];
        a0 += v * w[wi];
        a1 += v * w[wi + 1];
      }
      out[t * lanes + l] = a0;
      out[t * lanes + l + 1] = a1;
    }
  }
}
