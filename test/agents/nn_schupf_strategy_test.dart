import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/nn/nn_schupf_strategy.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import 'ai_test_fixtures.dart';

Card _c(CardFace f, [CardColor c = CardColor.black]) => Card(f, c);

void main() {
  group('NnSchupfStrategy, partner called Grand Tichu', () {
    // Bot 3's hand in a played round where its partner called Grand Tichu
    // and the shipped net passed the 8 instead of the King.
    final hand = [
      _c(CardFace.seven),
      _c(CardFace.four, CardColor.red),
      _c(CardFace.four),
      _c(CardFace.three),
      _c(CardFace.ten, CardColor.blue),
      _c(CardFace.five, CardColor.red),
      _c(CardFace.queen, CardColor.red),
      _c(CardFace.dog, CardColor.special),
      _c(CardFace.six, CardColor.green),
      _c(CardFace.nine),
      _c(CardFace.eight, CardColor.red),
      _c(CardFace.two, CardColor.red),
      _c(CardFace.seven, CardColor.green),
      _c(CardFace.king, CardColor.red),
    ];
    const grand = {aiTestPartnerId: TichuCall.grandTichu};

    test('the shipped net passes the strongest card', () async {
      final (network, _, _) = Mlp.fromSafetensorsBytes(
        File(ShippedBots.schupfAsset).readAsBytesSync(),
      );
      final strategy = NnSchupfStrategy(network: network, extended: true);
      final pass = await strategy.selectSchupfCards(
        aiSnapshot(myHand: hand, tichuCalls: grand),
        aiTestSelfId,
      );
      expect(pass.toPartner.face, CardFace.king);
    });

    test('any net passes the strongest card, never the Dog', () async {
      final withDragon = [...hand.take(13), _c(CardFace.dragon)];
      for (final seed in [1, 2, 3, 4, 5]) {
        final network = Mlp(
          layerSizes: [SchupfFeatures.size, 8, 1],
          seed: seed,
        );
        final pass = await NnSchupfStrategy(network: network).selectSchupfCards(
          aiSnapshot(myHand: withDragon, tichuCalls: grand),
          aiTestSelfId,
        );
        expect(pass.toPartner.face, CardFace.dragon, reason: 'seed $seed');
        expect({pass.toLeft, pass.toPartner, pass.toRight}, hasLength(3));
      }
    });

    test('strongest card: Phoenix over Ace, never the Dog', () {
      expect(
        NnSchupfStrategy.strongestForGrandPartner([
          _c(CardFace.dog, CardColor.special),
          _c(CardFace.ace),
          _c(CardFace.phoenix, CardColor.special),
        ]),
        2,
      );
    });
  });
}
