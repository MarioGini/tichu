import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/bot_schupf.dart';
import 'package:tichu/agents/partner_convention.dart';
import 'package:tichu/agents/rule_schupf_strategy.dart';
import 'package:tichu/agents/schupf_strategy.dart';
import 'package:tichu/agents/smart_ai_agent.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import 'ai_test_fixtures.dart';

void main() {
  const strategy = DefaultSchupfStrategy(bestToPartner: true);

  group('DefaultSchupfStrategy(bestToPartner)', () {
    test(
      'passes the Dragon to the partner, odd low left, even low right',
      () async {
        final action = await strategy.selectSchupfCards(
          aiSnapshot(
            myHand: [
              Card(CardFace.dragon, CardColor.special),
              Card(CardFace.ace, CardColor.red),
              Card(CardFace.two, CardColor.red),
              Card(CardFace.three, CardColor.blue),
              Card(CardFace.seven, CardColor.green),
              Card(CardFace.nine, CardColor.black),
              Card(CardFace.king, CardColor.black),
            ],
          ),
          aiTestSelfId,
        );
        expect(action.toPartner.face, CardFace.dragon);
        expect(action.toLeft.face, CardFace.three);
        expect(action.toRight.face, CardFace.two);
      },
    );

    test('the Phoenix counts above the Dragon', () async {
      final action = await strategy.selectSchupfCards(
        aiSnapshot(
          myHand: [
            Card(CardFace.dragon, CardColor.special),
            Card(CardFace.phoenix, CardColor.special),
            Card(CardFace.ace, CardColor.red),
            Card(CardFace.four, CardColor.red),
            Card(CardFace.five, CardColor.blue),
          ],
        ),
        aiTestSelfId,
      );
      expect(action.toPartner.face, CardFace.phoenix);
    });

    test(
      'never passes the Phoenix to an opponent for lack of a low card',
      () async {
        // No even card up to 10: the right opponent gets the lowest normal.
        final action = await strategy.selectSchupfCards(
          aiSnapshot(
            myHand: [
              Card(CardFace.dragon, CardColor.special),
              Card(CardFace.phoenix, CardColor.special),
              Card(CardFace.three, CardColor.blue),
              Card(CardFace.five, CardColor.green),
              Card(CardFace.king, CardColor.black),
            ],
          ),
          aiTestSelfId,
        );
        expect(action.toLeft.face, CardFace.three);
        expect(action.toRight.face, CardFace.five);
        expect(action.toPartner.face, CardFace.phoenix);
      },
    );

    test('a player who called Tichu keeps the strength', () async {
      final action = await strategy.selectSchupfCards(
        aiSnapshot(
          myHand: [
            Card(CardFace.dragon, CardColor.special),
            Card(CardFace.two, CardColor.red),
            Card(CardFace.three, CardColor.blue),
            Card(CardFace.six, CardColor.green),
          ],
          tichuCalls: {aiTestSelfId: TichuCall.grandTichu},
        ),
        aiTestSelfId,
      );
      expect(action.toPartner.face, CardFace.six);
    });

    test('keeps a bomb whole', () async {
      final action = await strategy.selectSchupfCards(
        aiSnapshot(
          myHand: [
            for (final color in [
              CardColor.red,
              CardColor.blue,
              CardColor.green,
              CardColor.black,
            ])
              Card(CardFace.ace, color),
            Card(CardFace.king, CardColor.red),
            Card(CardFace.two, CardColor.red),
            Card(CardFace.three, CardColor.blue),
          ],
        ),
        aiTestSelfId,
      );
      expect(action.toPartner.face, CardFace.king);
    });
  });

  group('BotConfig.withSchupf', () {
    test('best to partner: the heuristic pass, no convention', () {
      final config = const BotConfig(ruleSchupf: true)
          .withSchupf(BotSchupf.bestToPartner);
      expect(config.ruleSchupf, isFalse);
      expect(config.convention, PartnerConvention.none);
      final agent = config.build(aiTestSelfId) as SmartAiAgent;
      expect(
        agent.schupfStrategy,
        isA<DefaultSchupfStrategy>().having(
          (s) => s.bestToPartner,
          'bestToPartner',
          isTrue,
        ),
      );
    });

    test('2+HC Odd: the rule pass and its convention', () {
      final config = BotConfig.heuristic.withSchupf(BotSchupf.twoHighCardsOdd);
      expect(config.convention, RuleSchupfStrategy.convention);
      final agent = config.build(aiTestSelfId) as SmartAiAgent;
      expect(agent.schupfStrategy, isA<RuleSchupfStrategy>());
    });
  });
}
