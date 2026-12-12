import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/smart_ai_agent.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import 'smart_ai_test_helpers.dart';

void main() {
  late SmartAiAgent agent;

  setUp(() {
    agent = SmartAiAgent(aiId);
  });

  test('wishes for the card it schupfed to the next player', () async {
    final schupfed = Card(CardFace.seven, CardColor.red);
    final schupfAgent = SmartAiAgent(
      aiId,
      schupfStrategy: FixedSchupfStrategy(
        toLeft: schupfed,
        toPartner: Card(CardFace.three, CardColor.green),
        toRight: Card(CardFace.two, CardColor.black),
      ),
    );
    await schupfAgent.selectSchupfCards(
      aiSnapshot(
        myHand: [
          schupfed,
          Card(CardFace.three, CardColor.green),
          Card(CardFace.two, CardColor.black),
          Card(CardFace.mahJong, CardColor.special),
        ],
      ),
    );

    // The Mah Jong is the only card left, so it is played with a wish; the
    // left opponent still holds the seven.
    final action = await schupfAgent.selectTurn(
      aiSnapshot(
        myHand: [Card(CardFace.mahJong, CardColor.special)],
        otherHands: {
          leftId: [schupfed, ...defaultHand()],
        },
        deck: emptyDeck(),
      ),
    );
    expect((action as PlayTurnAction).inputWish, CardFace.seven);
  });

  group('wish enforcement', () {
    test('plays a card fulfilling the wish when possible', () async {
      final hand = [
        Card(CardFace.seven, CardColor.red),
        Card(CardFace.ten, CardColor.blue),
        Card(CardFace.king, CardColor.green),
      ];
      final deckTurn = TichuTurn(TurnType.single, [
        Card(CardFace.five, CardColor.black),
      ]);
      // Active wish for a seven.
      final deck = DeckState(deckTurn, CardFace.seven);
      deck.currentWinner = leftId;
      final snapshot = aiSnapshot(myHand: hand, deck: deck);

      final action = await agent.selectTurn(snapshot);
      expect(action, isA<PlayTurnAction>());
      final play = action as PlayTurnAction;
      expect(play.cards.any((c) => c.face == CardFace.seven), true);
    });

    test(
      'does not pass for partner support when wish is fulfillable',
      () async {
        final hand = [
          Card(CardFace.seven, CardColor.red),
          Card(CardFace.king, CardColor.blue),
        ];
        final deckTurn = TichuTurn(TurnType.single, [
          Card(CardFace.five, CardColor.black),
        ]);
        final deck = DeckState(deckTurn, CardFace.seven)
          ..currentWinner = partnerId;

        final snapshot = aiSnapshot(
          myHand: hand,
          deck: deck,
          otherHands: {
            leftId: defaultHand(),
            partnerId: [
              Card(CardFace.two, CardColor.red),
              Card(CardFace.three, CardColor.blue),
            ],
            rightId: defaultHand(),
          },
          tichuCalls: {partnerId: TichuCall.tichu},
          lastPlayedBy: partnerId,
          lastPlayedTurn: deckTurn,
        );

        final action = await agent.selectTurn(snapshot);
        expect(action, isA<PlayTurnAction>());
        final play = action as PlayTurnAction;
        expect(play.cards.any((c) => c.face == CardFace.seven), isTrue);
      },
    );
  });
}
