import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/nn/mlp.dart';

void main() {
  // The forward pass sums only the nonzero inputs, four outputs at a time;
  // the dense first layer plus predictFromFirstLayer sums every input in
  // order. Both must give the same bits (the web and native search deal
  // their worlds from the belief net's outputs).
  for (final sizes in [
    [30, 1],
    [30, 17, 1],
    [30, 24, 13, 6, 1],
  ]) {
    test('the sparse forward pass is bit for bit the dense one, $sizes', () {
      final net = Mlp(layerSizes: sizes, seed: 3);
      final rng = Random(7);
      // Sparse, with zeros and negatives, like the real features.
      double value() => rng.nextDouble() < 0.6 ? 0.0 : rng.nextDouble() * 2 - 1;
      for (var t = 0; t < 200; t++) {
        final input = Float64List.fromList([
          for (var i = 0; i < sizes.first; i++) value(),
        ]);
        final dense = net.predictFromFirstLayer(
          net.firstLayerPreActivation(input),
        );
        expect(net.predict(input), dense);
        expect(net.predictAll(input).single, dense);
      }
    });
  }
}
