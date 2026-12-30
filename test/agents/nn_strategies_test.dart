import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/nn/nn_play_selection_strategy.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import 'ai_test_fixtures.dart';

void main() {
  final hand = [
    Card(CardFace.two, CardColor.red),
    Card(CardFace.five, CardColor.blue),
    Card(CardFace.king, CardColor.green),
  ];
  final plays = [
    for (final c in hand) getTurn([c]),
  ];

  group('belief inputs', () {
    final belief = BeliefModel(
      Mlp(layerSizes: [stateFeatureCount, 8, 56 * 3], seed: 9),
    );
    const withBelief =
        totalFeatureCount + NnPlaySelectionStrategy.beliefInputCount;
    test('a belief-input net needs the belief model, and vice versa', () {
      expect(
        () => NnPlaySelectionStrategy(
          seat: aiSelf,
          network: Mlp(layerSizes: [withBelief, 1], seed: 1),
        ),
        throwsArgumentError,
      );
      expect(
        () => NnPlaySelectionStrategy(
          seat: aiSelf,
          network: Mlp(layerSizes: [totalFeatureCount, 1], seed: 1),
          belief: belief,
        ),
        throwsArgumentError,
      );
    });
    test('the belief follows the state in the scored input', () {
      // A 599-input net scores through the state + belief prefix (the
      // zero-weight warm start's equivalence is tested in Python).
      final snap = aiSnapshot(
        myHand: [
          Card(CardFace.two, CardColor.red),
          Card(CardFace.king, CardColor.green),
        ],
      );
      final plays = [
        for (final c in snap.hands[aiSelf]) getTurn([c]),
      ];
      final strategy = NnPlaySelectionStrategy(
        seat: aiSelf,
        network: Mlp(layerSizes: [withBelief, 1], seed: 2),
        belief: belief,
      );
      final q = strategy.pointValues(snap, plays, canPass: false);
      expect(q, hasLength(2));
      expect(q.every((v) => v.isFinite), isTrue);
      final p = belief.playInputs(snap, aiSelf);
      expect(p, hasLength(56 * 3));
      final holders = belief.holderProbabilities(snap, aiSelf);
      final unseen = CardKnowledge.of(snap, aiSelf).unseen;
      for (var slot = 0; slot < 56; slot++) {
        // Nothing about the cards this player sees.
        expect(
          p.sublist(slot * 3, slot * 3 + 3),
          unseen.contains(cardOfSlot(slot)) ? holders[slot] : [0, 0, 0],
        );
      }
    });
  });

  test('a play net file carries the belief net it reads', () {
    // rl/play/play_fixtures.py: a 599-input play net and its small belief net.
    final bytes = File('test/fixtures/belief_input_play_net.safetensors')
        .readAsBytesSync();
    final play = LoadedNet.fromBytes(bytes);
    expect(play.network.inputSize, totalFeatureCount + 56 * 3);
    expect(play.belief!.hasStructure, isFalse);
    final agent = BotConfig(play: play).build(aiSelf);
    final strategy = agent.playPolicy as NnPlaySelectionStrategy;
    expect(strategy.belief, isNotNull);
    expect(
      agent.playPolicy.pointValues(
        aiSnapshot(myHand: hand),
        plays,
        canPass: true,
      ),
      hasLength(4),
    );
    // A net without belief inputs carries none.
    expect(
      LoadedNet.fromBytes(File(ShippedBots.playPolicyAsset).readAsBytesSync())
          .belief,
      isNull,
    );
  });

  test('nets of other input sizes are rejected', () {
    // 431: the v9 layout (rl/schema/upgrade_net.py widens such nets).
    for (final size in [431, 320]) {
      expect(
        () => NnPlaySelectionStrategy(
          seat: aiSelf,
          network: Mlp(layerSizes: [size, 1], seed: 1),
        ),
        throwsArgumentError,
      );
    }
  });

  group('NnPlaySelectionStrategy.selectTurnOrPass', () {
    for (final seed in [1, 2, 3, 4, 5]) {
      test('returns a legal play, never pass when pass is illegal '
          '(seed $seed)', () {
        final strategy = NnPlaySelectionStrategy(
          seat: aiSelf,
          network: Mlp(layerSizes: [totalFeatureCount, 8, 1], seed: seed),
        );
        final snapshot = aiSnapshot(myHand: hand);
        final selected = strategy.selectTurnOrPass(
          snapshot,
          plays,
          canPass: false,
        );
        expect(selected, isNotNull);
        expect(plays, contains(selected));
      });
    }

    test('passes when no plays are legal and pass is allowed', () {
      final strategy = NnPlaySelectionStrategy(
        seat: aiSelf,
        network: Mlp(layerSizes: [totalFeatureCount, 1], seed: 1),
      );
      final snapshot = aiSnapshot(myHand: hand);
      expect(
        strategy.selectTurnOrPass(snapshot, const [], canPass: true),
        isNull,
      );
    });
  });
}
