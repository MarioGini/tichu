import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/agents/nn/value_transformer.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import 'ai_test_fixtures.dart';

/// An outcome certain of class [c] with card-point difference [diff].
RoundOutcome _certain(int c, double diff) {
  final p = Float64List(outcomeClasses)..[c] = 1;
  final d = Float64List(outcomeClasses)
    ..[0] = doubleVictoryPoints
    ..[1] = -doubleVictoryPoints
    ..[c] = c < 2 ? (c == 0 ? 200 : -200) : diff;
  return RoundOutcome(p, d);
}

/// Class of a normal round: [first] out first, [last] last (relative seats).
int _ends(int first, int last) => 2 + 4 * first + last;

const List<TichuCall> _none = [
  TichuCall.none,
  TichuCall.none,
  TichuCall.none,
  TichuCall.none,
];

void main() {
  group('roundPointsOf', () {
    test('a normal round splits 100 card points by the difference', () {
      expect(roundPointsOf(_certain(_ends(1, 0), 20), calls: _none), (60, 40));
    });

    test('a double victory gives 200 to one team', () {
      expect(roundPointsOf(_certain(0, 0), calls: _none), (200, 0));
      expect(roundPointsOf(_certain(1, 0), calls: _none), (0, 200));
    });

    test('a call wins its bonus when its seat goes out first', () {
      const calls = [
        TichuCall.tichu,
        TichuCall.none,
        TichuCall.none,
        TichuCall.grandTichu,
      ];
      // Self out first: our Tichu won, their Grand Tichu lost.
      expect(roundPointsOf(_certain(_ends(0, 1), 0), calls: calls), (
        150,
        -150,
      ));
      // Right out first: the reverse.
      expect(roundPointsOf(_certain(_ends(3, 0), 0), calls: calls), (-50, 250));
    });

    test('a known first out overrides the prediction', () {
      const calls = [
        TichuCall.tichu,
        TichuCall.none,
        TichuCall.none,
        TichuCall.none,
      ];
      expect(
        roundPointsOf(_certain(_ends(0, 1), 0), calls: calls, firstOut: 2),
        (-50, 50),
      );
    });

    test('a double victory splits who is first between the partners', () {
      expect(_certain(0, 0).firstOut, [0.5, 0, 0.5, 0]);
    });

    test('a double victory goes to the partner more likely out first', () {
      final probability = Float64List(outcomeClasses)
        ..[0] = 0.4
        ..[_ends(0, 1)] = 0.45
        ..[_ends(2, 1)] = 0.15;
      final first = RoundOutcome(
        probability,
        Float64List(outcomeClasses),
      ).firstOut;
      expect(first[0], closeTo(0.45 + 0.4 * 0.75, 1e-12));
      expect(first[2], closeTo(0.15 + 0.4 * 0.25, 1e-12));
      expect(first[1] + first[3], 0);
    });
  });

  test('roundPointsAll: the batch gives each leaf its own roundPoints', () {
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
    final batch = evaluator.roundPointsAll(leaves);
    expect(batch, hasLength(leaves.length));
    for (final (i, (snapshot, id)) in leaves.indexed) {
      expect(batch[i], evaluator.roundPoints(snapshot, id), reason: 'leaf $i');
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
