import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/nn/nn_play_selection_strategy.dart';
import 'package:tichu/agents/nn/policy_sampling.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import 'ai_test_fixtures.dart';

/// Softmax of [points] / [temperature].
List<double> softmax(List<double> points, double temperature) {
  final top = points.reduce(max);
  final w = [for (final p in points) exp((p - top) / temperature)];
  final sum = w.reduce((a, b) => a + b);
  return [for (final x in w) x / sum];
}

void main() {
  test('draws follow softmax(points / temperature)', () {
    final sampling = PolicySampling(temperature: 10, random: Random(3));
    const points = [0.0, 10.0, -20.0];
    final counts = List<int>.filled(points.length, 0);
    const n = 20000;
    for (var i = 0; i < n; i++) {
      counts[sampling.draw(points)]++;
    }
    final p = softmax(points, 10);
    for (var i = 0; i < points.length; i++) {
      expect(counts[i] / n, closeTo(p[i], 0.015));
    }
  });

  test('a temperature must be positive', () {
    expect(
      () => PolicySampling(temperature: 0, random: Random(1)),
      throwsArgumentError,
    );
  });

  test('the play net with sampling draws each turn and the pass as often as '
      'its point values say', () {
    final hand = [
      Card(CardFace.three, CardColor.red),
      Card(CardFace.seven, CardColor.blue),
      Card(CardFace.king, CardColor.green),
    ];
    final plays = [
      for (final c in hand) TichuTurn(TurnType.single, [c]),
    ];
    final network = Mlp(layerSizes: [totalFeatureCount, 8, 1], seed: 4);
    final argmax = NnPlaySelectionStrategy(
      playerId: aiTestSelfId,
      network: network,
    );
    final sampled = NnPlaySelectionStrategy(
      playerId: aiTestSelfId,
      network: network,
      sampling: PolicySampling(temperature: 0.5, random: Random(7)),
    );
    final snapshot = aiSnapshot(myHand: hand);
    final p = softmax(argmax.pointValues(snapshot, plays, canPass: true), 0.5);
    final counts = List<int>.filled(plays.length + 1, 0);
    const n = 4000;
    for (var i = 0; i < n; i++) {
      final turn = sampled.selectTurnOrPass(
        snapshot,
        plays,
        snapshot.deck,
        hand,
        canPass: true,
      );
      counts[turn == null ? plays.length : plays.indexOf(turn)]++;
    }
    for (var i = 0; i < counts.length; i++) {
      expect(counts[i] / n, closeTo(p[i], 0.03));
    }
  });
}
