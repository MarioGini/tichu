import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/nn/linear.dart';

void main() {
  final random = Random(4);
  Float64List values(int n) => Float64List.fromList([
    for (var i = 0; i < n; i++) random.nextDouble() * 2 - 1,
  ]);

  for (final simd in [true, false]) {
    test('applyAll matches apply bit for bit (simd: $simd)', () {
      // 19 rows: blocks of 4 and a remainder; 13 inputs: padded lanes.
      for (final (inputs, outputs) in [(13, 7), (32, 16)]) {
        final linear = Linear(
          values(inputs * outputs),
          values(outputs),
          inputs,
          simd: simd,
        );
        expect(linear.outputs, outputs);
        final xs = [for (var t = 0; t < 19; t++) values(inputs)];
        final batch = [for (var t = 0; t < 19; t++) Float64List(outputs)];
        linear.applyAll(xs, batch, 19);
        for (var t = 0; t < 19; t++) {
          final one = Float64List(outputs);
          linear.apply(xs[t], one);
          expect(batch[t], one, reason: 'row $t');
        }
      }
    });
  }

  test('float64 and SIMD agree to float32 precision', () {
    final weight = values(13 * 7);
    final bias = values(7);
    final x = values(13);
    final a = Float64List(7);
    final b = Float64List(7);
    Linear(weight, bias, 13, simd: true).apply(x, a);
    Linear(weight, bias, 13, simd: false).apply(x, b);
    for (var o = 0; o < 7; o++) {
      expect(a[o], closeTo(b[o], 1e-5));
    }
  });
}
