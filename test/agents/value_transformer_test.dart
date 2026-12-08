import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/nn/value_model.dart';
import 'package:tichu/agents/nn/value_transformer.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import 'ai_test_fixtures.dart';
import 'feature_encoder_fixtures.dart';

/// `rl/value_export.py --test-net`: a small random net, and rows (early and
/// endgame positions) with the outputs and value PyTorch computes.
const _net = 'test/fixtures/value_transformer_test_net.safetensors';
const _rows = 'test/fixtures/value_transformer_test_net.json';

void main() {
  final net = ValueTransformer.fromSafetensorsBytes(
    File(_net).readAsBytesSync(),
  );
  final rows = (jsonDecode(File(_rows).readAsStringSync()) as List)
      .cast<Map<String, dynamic>>();

  test('reads the net shape from the metadata', () {
    expect(net.dim, 16);
    expect(net.heads, 2);
    expect(net.context, isTrue);
    expect(net.factored, isTrue);
    expect(net.scale, 100);
  });

  test('outputs and value match PyTorch on every fixture row', () {
    expect(rows, hasLength(24));
    for (final (i, row) in rows.indexed) {
      final s = (row['s'] as List).cast<num>().map((x) => x.toDouble());
      final h = (row['h'] as List).cast<int>();
      final out = net.outputs(s.toList(), h);
      final want = (row['outputs'] as List).cast<num>();
      expect(out, hasLength(want.length));
      for (var k = 0; k < want.length; k++) {
        expect(out[k], closeTo(want[k], 1e-4), reason: 'row $i output $k');
      }
      expect(
        net.outcome(out).diff,
        closeTo(row['value'] as num, 1e-3),
        reason: 'row $i value',
      );
    }
  });

  test('the float64 layers (the web) match PyTorch too', () {
    final web = ValueTransformer.fromSafetensorsBytes(
      File(_net).readAsBytesSync(),
      encoder:
          (file, prefix, {required dim, required heads, required layers}) =>
              dartTokenEncoder(
                file,
                prefix,
                dim: dim,
                heads: heads,
                layers: layers,
                simd: false,
              ),
    );
    for (final (i, row) in rows.indexed) {
      final s = (row['s'] as List).cast<num>().map((x) => x.toDouble());
      final h = (row['h'] as List).cast<int>();
      final out = web.outputs(s.toList(), h);
      final want = (row['outputs'] as List).cast<num>();
      for (var k = 0; k < want.length; k++) {
        expect(out[k], closeTo(want[k], 1e-4), reason: 'row $i output $k');
      }
    }
    // A batch: every position as on its own.
    final inputs = [
      for (final row in rows)
        (
          (row['s'] as List).cast<num>().map((x) => x.toDouble()).toList(),
          (row['h'] as List).cast<int>(),
        ),
    ];
    final batch = web.outputsAll(inputs);
    for (final (i, (s, h)) in inputs.indexed) {
      expect(batch[i], web.outputs(s, h), reason: 'row $i');
    }
  });

  test('outcome: class probabilities sum to 1, double victories fixed', () {
    final row = rows.first;
    final outcome = net.outcome(
      net.outputs(
        (row['s'] as List).cast<num>().map((x) => x.toDouble()).toList(),
        (row['h'] as List).cast<int>(),
      ),
    );
    expect(outcome.probability.reduce((a, b) => a + b), closeTo(1, 1e-9));
    expect(outcome.firstOut.reduce((a, b) => a + b), closeTo(1, 1e-9));
    expect(outcome.difference[0], doubleVictoryPoints);
    expect(outcome.difference[1], -doubleVictoryPoints);
  });

  test('inputs: state features and the true holders by relative seat', () {
    final snap = fxSnapshot(
      mine: [c(CardFace.two), c(CardFace.ace)],
      others: {
        aiTestLeftId: [c(CardFace.king, CardColor.red)],
        aiTestPartnerId: [c(CardFace.dragon)],
        aiTestRightId: [c(CardFace.five, CardColor.green), c(CardFace.dog)],
      },
    );
    final (s, h) = encodeTransformerInputs(snap, aiTestSelfId);
    final value = encodeValueFeatures(snap, aiTestSelfId);
    expect(s, value.sublist(0, s.length));
    for (var slot = 0; slot < h.length; slot++) {
      final k = [0, 1, 2].where((k) => value[s.length + slot * 3 + k] == 1);
      expect(h[slot], k.isEmpty ? -1 : k.single, reason: 'slot $slot');
    }
    expect(h.where((k) => k >= 0), hasLength(4));
    expect(net.estimate(snap, aiTestSelfId).diff.isFinite, isTrue);
  });
}
