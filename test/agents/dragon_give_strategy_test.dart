import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/dragon_give_strategy.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import 'ai_test_fixtures.dart';

void main() {
  const strategy = DefaultDragonGiveStrategy();

  group('DefaultDragonGiveStrategy', () {
    test('avoids left opponent who called tichu', () {
      final snapshot = aiSnapshot(
        myHand: [Card(CardFace.dragon, CardColor.special)],
        tichuCalls: {aiLeft: TichuCall.tichu},
      );

      expect(strategy.selectDragonGive(snapshot, aiSelf), 3);
    });

    test('gives to opponent with more cards when no tichu asymmetry', () {
      final snapshot = aiSnapshot(
        myHand: [Card(CardFace.dragon, CardColor.special)],
        otherHands: {
          aiLeft: [
            for (final face in CardFace.ranks.take(9))
              Card(face, CardColor.red),
          ],
          aiPartner: aiDefaultHand(),
          aiRight: [
            for (final face in CardFace.ranks.take(3))
              Card(face, CardColor.blue),
          ],
        },
      );

      expect(strategy.selectDragonGive(snapshot, aiSelf), 1);
    });

    test('gives to the right opponent when both hold as many cards', () {
      final snapshot = aiSnapshot(
        myHand: [Card(CardFace.dragon, CardColor.special)],
        otherHands: {
          aiLeft: [Card(CardFace.two, CardColor.red)],
          aiPartner: aiDefaultHand(),
          aiRight: [Card(CardFace.three, CardColor.blue)],
        },
      );

      expect(strategy.selectDragonGive(snapshot, aiSelf), 3);
    });
  });
}
