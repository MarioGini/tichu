import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/nn/nn_tichu_call_strategy.dart';
import 'package:tichu/agents/nn/tichu_call_actor.dart';
import 'package:tichu/agents/tichu_call_strategy.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import 'ai_test_fixtures.dart';
import 'mlp_safetensors_fixture.dart';

/// A call actor whose correction is the constant [bias].
TichuCallActor _actor({double bias = 0, double weight = 10}) =>
    TichuCallActor.fromBytes(
      mlpSafetensors(
        [callFeatureCount, 1],
        [Float32List(callFeatureCount)],
        [
          Float32List.fromList([bias]),
        ],
        metadata: {TichuCallActor.marginWeightKey: '$weight'},
      ),
    );

void main() {
  Card card(CardFace f, [CardColor c = CardColor.red]) => Card(f, c);
  final strong = aiSnapshot(
    myHand: [
      Card(CardFace.dragon, CardColor.special),
      Card(CardFace.phoenix, CardColor.special),
      for (final c in [CardColor.red, CardColor.blue, CardColor.green])
        card(CardFace.ace, c),
      for (final f in CardFace.ranks.take(9)) card(f, CardColor.black),
    ],
  );
  final weak = aiSnapshot(
    myHand: [
      Card(CardFace.dog, CardColor.special),
      for (final f in CardFace.ranks.take(12))
        card(f, f.index.isEven ? CardColor.red : CardColor.blue),
    ],
  );
  const heuristic = DefaultTichuCallStrategy();

  test('a zero correction calls as the heuristic', () async {
    final strategy = PolicyTichuCallStrategy(tichuActor: _actor());
    for (final s in [strong, weak]) {
      expect(
        await strategy.shouldCallTichu(s, aiTestSelfId),
        await heuristic.shouldCallTichu(s, aiTestSelfId),
      );
    }
    expect(await strategy.shouldCallTichu(strong, aiTestSelfId), isTrue);
    expect(await strategy.shouldCallTichu(weak, aiTestSelfId), isFalse);
  });

  test('the logit is the weighted margin plus the correction', () {
    final margin = heuristic.tichuMargin(strong, aiTestSelfId);
    expect(
      _actor(bias: -3, weight: 2).logit(strong, aiTestSelfId, margin),
      closeTo(2 * margin - 3, 1e-6),
    );
  });

  test('a large negative correction never calls, even when drawn', () async {
    final strategy = PolicyTichuCallStrategy(
      tichuActor: _actor(bias: -1000),
      random: Random(1),
    );
    for (var i = 0; i < 20; i++) {
      expect(await strategy.shouldCallTichu(strong, aiTestSelfId), isFalse);
    }
  });

  test('drawn calls follow sigmoid(logit)', () async {
    // Correction that puts the strong hand's logit at 0: half the draws call.
    final margin = heuristic.tichuMargin(strong, aiTestSelfId);
    final strategy = PolicyTichuCallStrategy(
      tichuActor: _actor(bias: -10 * margin),
      random: Random(7),
    );
    var calls = 0;
    for (var i = 0; i < 2000; i++) {
      if (await strategy.shouldCallTichu(strong, aiTestSelfId)) calls++;
    }
    expect(calls / 2000, closeTo(0.5, 0.05));
  });

  test('a file without the margin weight is no call actor', () {
    expect(
      () => TichuCallActor.fromBytes(
        mlpSafetensors([callFeatureCount, 1], [Float32List(callFeatureCount)], [
          Float32List(1),
        ]),
      ),
      throwsArgumentError,
    );
  });

  test(
    'a Grand actor with a zero correction calls Grand as the heuristic',
    () async {
      final grandStrong = aiSnapshot(
        myHand: [
          Card(CardFace.dragon, CardColor.special),
          Card(CardFace.phoenix, CardColor.special),
          card(CardFace.ace),
          card(CardFace.king),
          for (final f in CardFace.ranks.take(4)) card(f, CardColor.black),
        ],
      );
      final grandWeak = aiSnapshot(
        myHand: [
          card(CardFace.ace),
          for (final f in CardFace.ranks.take(7)) card(f, CardColor.black),
        ],
      );
      final strategy = PolicyTichuCallStrategy(grandActor: _actor());
      for (final s in [grandStrong, grandWeak]) {
        expect(
          await strategy.shouldCallGrandTichu(s, aiTestSelfId),
          await heuristic.shouldCallGrandTichu(s, aiTestSelfId),
        );
      }
      expect(
        await strategy.shouldCallGrandTichu(grandStrong, aiTestSelfId),
        isTrue,
      );
      expect(
        await strategy.shouldCallGrandTichu(grandWeak, aiTestSelfId),
        isFalse,
      );
      // Its correction moves Grand Tichu only: Tichu stays the heuristic's.
      final never = PolicyTichuCallStrategy(grandActor: _actor(bias: -1000));
      expect(
        await never.shouldCallGrandTichu(grandStrong, aiTestSelfId),
        isFalse,
      );
      expect(await never.shouldCallTichu(strong, aiTestSelfId), isTrue);
    },
  );
}
