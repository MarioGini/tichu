import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/agents/nn/value_transformer.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import 'ai_test_fixtures.dart';

void main() {
  group('RoundOutcome.firstOut', () {
    test('a double victory splits who is first between the partners', () {
      final probability = Float64List(outcomeClasses)..[0] = 1;
      expect(RoundOutcome(probability, Float64List(outcomeClasses)).firstOut, [
        0.5,
        0,
        0.5,
        0,
      ]);
    });

    test('a double victory goes to the partner more likely out first', () {
      final probability = Float64List(outcomeClasses)
        ..[0] = 0.4
        ..[2 + 1] = 0.45
        ..[2 + 4 * 2 + 1] = 0.15;
      final first = RoundOutcome(
        probability,
        Float64List(outcomeClasses),
      ).firstOut;
      expect(first[0], closeTo(0.45 + 0.4 * 0.75, 1e-12));
      expect(first[2], closeTo(0.15 + 0.4 * 0.25, 1e-12));
      expect(first[1] + first[3], 0);
    });
  });

  test('leads: the batch gives each leaf its own lead', () {
    final evaluator = loadLeafEvaluator(
      File('test/fixtures/value_transformer_test_net.safetensors')
          .readAsBytesSync(),
    );
    final leaves = [
      (
        aiSnapshot(
          myHand: aiDefaultHand(),
          tichuCalls: {aiTestLeftId: TichuCall.tichu},
        ),
        aiTestSelfId,
      ),
      (
        aiSnapshot(
          myHand: [Card(CardFace.ace, CardColor.red)],
          currentPlayerId: aiTestPartnerId,
        ),
        aiTestPartnerId,
      ),
      (aiSnapshot(myHand: aiDefaultHand()), aiTestRightId),
    ];
    final batch = evaluator.leads(leaves);
    expect(batch, hasLength(leaves.length));
    for (final (i, leaf) in leaves.indexed) {
      expect(batch[i], evaluator.leads([leaf]).single, reason: 'leaf $i');
    }
  });

  test('loadLeafEvaluator reads either net kind', () {
    expect(
      loadLeafEvaluator(
        File('test/fixtures/value_transformer_test_net.safetensors')
            .readAsBytesSync(),
      ),
      isA<TransformerLeafEvaluator>(),
    );
    // Any other file is an MLP for the value model, which checks its
    // shape: the play net is not a value net.
    expect(
      () => loadLeafEvaluator(
        File(ShippedBots.playPolicyAsset).readAsBytesSync(),
      ),
      throwsArgumentError,
    );
  });
}
