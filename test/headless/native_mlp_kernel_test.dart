import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/headless/native_mlp_kernel.dart';

/// The native kernel must score exactly like the Dart SIMD scorer: rollout
/// labels and duels replay bit for bit whichever scorer runs.
void main() {
  late Directory dir;
  late NativeMlpKernel kernel;

  setUpAll(() {
    dir = Directory.systemTemp.createTempSync('mlp_kernel_');
    final lib = '${dir.path}/libmlp_kernel.so';
    final build = Process.runSync(
      'native_kernel/build.sh',
      const [],
      environment: {'OUT': lib},
    );
    expect(build.exitCode, 0, reason: '${build.stdout}\n${build.stderr}');
    kernel = NativeMlpKernel.open(lib);
  });

  tearDownAll(() => dir.deleteSync(recursive: true));

  for (final (sizes, prefixLength) in [
    ([40, 36, 20, 9, 1], 25),
    ([431, 256, 128, 64, 1], 373),
    ([30, 1], 18),
  ]) {
    test('matches the SIMD scorer bit for bit for layers $sizes', () {
      final net = Mlp(layerSizes: sizes, seed: 3);
      final rng = Random(7);
      final simd = net.simdPrefixScorer(prefixLength);
      final native = kernel.scorer(net, prefixLength);
      final suffixLength = sizes.first - prefixLength;
      // Sparse inputs with zeros and negatives, like the real features.
      double value() => rng.nextDouble() < 0.6 ? 0.0 : rng.nextDouble() * 2 - 1;
      for (var decision = 0; decision < 20; decision++) {
        final prefix = Float64List.fromList([
          for (var i = 0; i < prefixLength; i++) value(),
        ]);
        simd.setPrefix(prefix);
        native.setPrefix(prefix);
        // Every count from a single action to several batches plus a rest.
        final count = 1 + decision % 11;
        final suffixes = Float64List.fromList([
          for (var i = 0; i < count * suffixLength; i++) value(),
        ]);
        final got = Float64List(count);
        native.scoreAll(suffixes, count, got);
        for (var a = 0; a < count; a++) {
          final want = simd.score(suffixes, a * suffixLength);
          expect(got[a], want, reason: 'decision $decision, action $a');
          expect(native.score(suffixes, a * suffixLength), want);
        }
      }
    });
  }

  for (final sizes in [
    [232, 256, 128, 1],
    [30, 10, 7, 1],
    [12, 1],
  ]) {
    test('column scorer matches the Dart one bit for bit for $sizes', () {
      final net = Mlp(layerSizes: sizes, seed: 4);
      final rng = Random(2);
      final dart = MlpColumnScorer(net);
      final native = kernel.columnScorer(net);
      // Sparse one-hot inputs, like a hand.
      double bit() => rng.nextDouble() < 0.1 ? 1.0 : 0.0;
      for (var decision = 0; decision < 10; decision++) {
        final base = Float64List.fromList([
          for (var i = 0; i < sizes.first; i++) bit(),
        ]);
        final pre = net.firstLayerPreActivation(base);
        // Every count from one candidate to several batches plus a rest.
        final count = 1 + decision * 7;
        final columns = Int32List.fromList([
          for (var i = 0; i < count * 3; i++) rng.nextInt(sizes.first),
        ]);
        final want = Float64List(count);
        final got = Float64List(count);
        dart.scoreColumns(pre, columns, 3, count, want);
        native.scoreColumns(pre, columns, 3, count, got);
        expect(got, want);
      }
    });
  }

  test('scorers of one net keep their own prefixes', () {
    final net = Mlp(layerSizes: const [20, 12, 1], seed: 5);
    final simd = net.simdPrefixScorer(10);
    final first = kernel.scorer(net, 10);
    final second = kernel.scorer(net, 10);
    final a = Float64List.fromList(List.generate(10, (i) => i.isEven ? 1 : 0));
    final b = Float64List.fromList(
      List.generate(10, (i) => i % 3 == 0 ? 1 : 0),
    );
    final suffix = Float64List.fromList(List.generate(10, (i) => i / 10));
    first.setPrefix(a);
    second.setPrefix(b);
    simd.setPrefix(a);
    expect(first.score(suffix), simd.score(suffix));
    simd.setPrefix(b);
    expect(second.score(suffix), simd.score(suffix));
  });
}
