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
      'kernels/build_native.sh',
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

  // Native memory is never freed and searches build fresh bots for every
  // rollout: the kernel must hand out one scorer per net and prefix length.
  test('shares one scorer per net and prefix length', () {
    final net = Mlp(layerSizes: const [20, 12, 1], seed: 5);
    final other = Mlp(layerSizes: const [20, 12, 1], seed: 5);
    final scorer = kernel.scorer(net, 10);
    expect(kernel.scorer(net, 10), same(scorer));
    expect(kernel.scorer(net, 12), isNot(same(scorer)));
    expect(kernel.scorer(other, 10), isNot(same(scorer)));
  });
}
