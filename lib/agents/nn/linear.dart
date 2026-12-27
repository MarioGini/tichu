// Dense layers of the Dart transformers (value_transformer.dart,
// belief_transformer.dart): float32 SIMD natively, float64 on the web.
import 'dart:typed_data';

/// `out = weight * x + bias`. The vectors are [Float64List]s by type: through
/// a `List<double>` every element read or written is a call and a boxed
/// double.
///
/// Natively in float32 lanes of 4 ([SimdLinear]); where Float32x4 is
/// emulated (dart2js: an object per operation, ~2x slower than plain
/// doubles even before the 4-token blocking) in float64 ([Float64Linear]).
abstract interface class Linear {
  factory Linear(
    Float64List weight,
    Float64List bias,
    int inputs, {
    bool simd = simdByDefault,
  }) => simd
      ? SimdLinear(weight, bias, inputs)
      : Float64Linear(weight, bias, inputs);

  int get outputs;

  void apply(Float64List x, Float64List out);

  /// [apply] of the first [n] of [xs] into [outs], bit for bit the same.
  void applyAll(List<Float64List> xs, List<Float64List> outs, int n);
}

/// Whether [Linear]s default to Float32x4: not on the web, where it is
/// emulated (as Flutter's `kIsWeb`).
const bool simdByDefault = !bool.fromEnvironment('dart.library.js_interop');

/// [Linear] in float32 lanes of 4 (Float32x4: SSE / NEON natively), about
/// 4x the float64 loop; the inputs are padded to a multiple of 4 with zero
/// weights.
class SimdLinear implements Linear {
  final Float32x4List _weight;
  final Float64List bias;
  final int inputs;
  final int _lanes;
  final Float32List _x;
  final Float32x4List _x4;

  /// Four inputs side by side for [applyAll], and as lanes.
  final Float32List _xs;
  final Float32x4List _xs4;

  factory SimdLinear(Float64List weight, Float64List bias, int inputs) {
    final lanes = (inputs + 3) ~/ 4;
    final padded = Float32List(bias.length * lanes * 4);
    for (var o = 0; o < bias.length; o++) {
      for (var i = 0; i < inputs; i++) {
        padded[o * lanes * 4 + i] = weight[o * inputs + i];
      }
    }
    return SimdLinear._(
      Float32x4List.view(padded.buffer),
      bias,
      inputs,
      lanes,
      Float32List(lanes * 4),
      Float32List(4 * lanes * 4),
    );
  }

  SimdLinear._(
    this._weight,
    this.bias,
    this.inputs,
    this._lanes,
    this._x,
    this._xs,
  ) : _x4 = Float32x4List.view(_x.buffer),
      _xs4 = Float32x4List.view(_xs.buffer);

  @override
  int get outputs => bias.length;

  @override
  void apply(Float64List x, Float64List out) {
    final to = _x;
    for (var i = 0; i < inputs; i++) {
      to[i] = x[i];
    }
    _multiply(out);
  }

  /// The product of the input in [_x4] into [out].
  @pragma('vm:unsafe:no-bounds-checks')
  void _multiply(Float64List out) {
    final bias = this.bias;
    // The loops below skip bounds checks.
    if (out.length < bias.length) {
      throw RangeError.range(out.length, bias.length, null, 'out.length');
    }
    final x4 = _x4;
    final w = _weight;
    final lanes = _lanes;
    // Four outputs side by side: their sums do not wait for each other.
    // Each runs in the order of the loop below, so the bits are the same.
    var o = 0;
    for (; o + 4 <= bias.length; o += 4) {
      var a0 = Float32x4.zero();
      var a1 = Float32x4.zero();
      var a2 = Float32x4.zero();
      var a3 = Float32x4.zero();
      final row0 = o * lanes;
      final row1 = row0 + lanes;
      final row2 = row1 + lanes;
      final row3 = row2 + lanes;
      for (var i = 0; i < lanes; i++) {
        final xv = x4[i];
        a0 += w[row0 + i] * xv;
        a1 += w[row1 + i] * xv;
        a2 += w[row2 + i] * xv;
        a3 += w[row3 + i] * xv;
      }
      out[o] = bias[o] + a0.x + a0.y + a0.z + a0.w;
      out[o + 1] = bias[o + 1] + a1.x + a1.y + a1.z + a1.w;
      out[o + 2] = bias[o + 2] + a2.x + a2.y + a2.z + a2.w;
      out[o + 3] = bias[o + 3] + a3.x + a3.y + a3.z + a3.w;
    }
    for (; o < bias.length; o++) {
      var acc = Float32x4.zero();
      final row = o * lanes;
      for (var i = 0; i < lanes; i++) {
        acc += w[row + i] * x4[i];
      }
      out[o] = bias[o] + acc.x + acc.y + acc.z + acc.w;
    }
  }

  /// [apply] of the first [n] of [xs] into [outs], four at a time: each
  /// weight vector is loaded once for the four. Every sum runs in the same
  /// order as in [apply], so the outputs are bit for bit the same.
  @override
  void applyAll(List<Float64List> xs, List<Float64List> outs, int n) {
    final lanes = _lanes;
    final x4 = _xs4;
    final w = _weight;
    var t = 0;
    for (; t + 4 <= n; t += 4) {
      for (var k = 0; k < 4; k++) {
        final x = xs[t + k];
        final base = k * lanes * 4;
        for (var i = 0; i < inputs; i++) {
          _xs[base + i] = x[i];
        }
      }
      final o0 = outs[t];
      final o1 = outs[t + 1];
      final o2 = outs[t + 2];
      final o3 = outs[t + 3];
      for (var o = 0; o < bias.length; o++) {
        var a0 = Float32x4.zero();
        var a1 = Float32x4.zero();
        var a2 = Float32x4.zero();
        var a3 = Float32x4.zero();
        final row = o * lanes;
        for (var i = 0; i < lanes; i++) {
          final wv = w[row + i];
          a0 += wv * x4[i];
          a1 += wv * x4[lanes + i];
          a2 += wv * x4[2 * lanes + i];
          a3 += wv * x4[3 * lanes + i];
        }
        final b = bias[o];
        o0[o] = b + a0.x + a0.y + a0.z + a0.w;
        o1[o] = b + a1.x + a1.y + a1.z + a1.w;
        o2[o] = b + a2.x + a2.y + a2.z + a2.w;
        o3[o] = b + a3.x + a3.y + a3.z + a3.w;
      }
    }
    for (; t < n; t++) {
      apply(xs[t], outs[t]);
    }
  }
}

/// [Linear] in float64, for the web: the same four-input blocking as
/// [SimdLinear], each sum in the order of [apply].
class Float64Linear implements Linear {
  final Float64List _weight;
  final Float64List bias;
  final int inputs;

  Float64Linear(this._weight, this.bias, this.inputs);

  @override
  int get outputs => bias.length;

  @override
  void apply(Float64List x, Float64List out) {
    final w = _weight;
    for (var o = 0; o < bias.length; o++) {
      final row = o * inputs;
      var acc = 0.0;
      for (var i = 0; i < inputs; i++) {
        acc += w[row + i] * x[i];
      }
      out[o] = bias[o] + acc;
    }
  }

  @override
  void applyAll(List<Float64List> xs, List<Float64List> outs, int n) {
    final w = _weight;
    var t = 0;
    for (; t + 4 <= n; t += 4) {
      final x0 = xs[t];
      final x1 = xs[t + 1];
      final x2 = xs[t + 2];
      final x3 = xs[t + 3];
      final o0 = outs[t];
      final o1 = outs[t + 1];
      final o2 = outs[t + 2];
      final o3 = outs[t + 3];
      for (var o = 0; o < bias.length; o++) {
        final row = o * inputs;
        var a0 = 0.0;
        var a1 = 0.0;
        var a2 = 0.0;
        var a3 = 0.0;
        for (var i = 0; i < inputs; i++) {
          final wv = w[row + i];
          a0 += wv * x0[i];
          a1 += wv * x1[i];
          a2 += wv * x2[i];
          a3 += wv * x3[i];
        }
        final b = bias[o];
        o0[o] = b + a0;
        o1[o] = b + a1;
        o2[o] = b + a2;
        o3[o] = b + a3;
      }
    }
    for (; t < n; t++) {
      apply(xs[t], outs[t]);
    }
  }
}
