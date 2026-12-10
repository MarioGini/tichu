import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/smart_ai_agent.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import 'smart_ai_test_helpers.dart';

void main() {
  late SmartAiAgent agent;

  setUp(() {
    agent = SmartAiAgent(aiId);
  });

  group('selectTurn', () {
    test('returns play cards as mutable list', () async {
      final snapshot = aiSnapshot(
        myHand: [Card(CardFace.phoenix, CardColor.special)],
        deck: emptyDeck(),
      );

      final action = await agent.selectTurn(snapshot);
      expect(action, isA<PlayTurnAction>());

      final play = action as PlayTurnAction;
      expect(play.cards.single.face, CardFace.phoenix);
      expect(() => play.cards.sort(compareCards), returnsNormally);
    });

    test('follows with a higher single when required', () async {
      final hand = [
        Card(CardFace.three, CardColor.red),
        Card(CardFace.eight, CardColor.blue),
        Card(CardFace.king, CardColor.green),
      ];
      final deckTurn = TichuTurn(TurnType.single, [
        Card(CardFace.five, CardColor.black),
      ]);
      final deck = DeckState(deckTurn, CardFace.none);
      deck.currentWinner = leftId;
      final snapshot = aiSnapshot(myHand: hand, deck: deck);

      final action = await agent.selectTurn(snapshot);
      expect(action, isA<PlayTurnAction>());
      final play = action as PlayTurnAction;
      expect(play.cards.length, 1);
      // The played card must beat the 5 on the deck.
      expect(play.cards.first.value, greaterThan(5));
    });

    test('passes when it cannot beat the deck', () async {
      final hand = [
        Card(CardFace.two, CardColor.red),
        Card(CardFace.three, CardColor.blue),
      ];
      final deckTurn = TichuTurn(TurnType.single, [
        Card(CardFace.ace, CardColor.black),
      ]);
      final deck = DeckState(deckTurn, CardFace.none);
      deck.currentWinner = leftId;
      final snapshot = aiSnapshot(myHand: hand, deck: deck);

      final action = await agent.selectTurn(snapshot);
      expect(action, isA<PassAction>());
    });

    test('does not play phoenix as single on low card', () async {
      final hand = [
        Card(CardFace.phoenix, CardColor.special),
        Card(CardFace.seven, CardColor.red),
      ];
      final deckTurn = TichuTurn(TurnType.single, [
        Card(CardFace.six, CardColor.black),
      ]);
      final deck = DeckState(deckTurn, CardFace.none);
      deck.currentWinner = leftId;
      final snapshot = aiSnapshot(myHand: hand, deck: deck);

      final action = await agent.selectTurn(snapshot);
      expect(action, isA<PlayTurnAction>());
      final play = action as PlayTurnAction;
      expect(play.cards.length, 1);
      expect(play.cards.first.face, CardFace.seven);
    });

    test('prefers ace over phoenix when ace already wins the trick', () async {
      final hand = [
        Card(CardFace.phoenix, CardColor.special),
        Card(CardFace.ace, CardColor.red),
      ];
      final deckTurn = TichuTurn(TurnType.single, [
        Card(CardFace.king, CardColor.black),
      ]);
      final deck = DeckState(deckTurn, CardFace.none);
      deck.currentWinner = leftId;
      final snapshot = aiSnapshot(myHand: hand, deck: deck);

      final action = await agent.selectTurn(snapshot);
      expect(action, isA<PlayTurnAction>());
      final play = action as PlayTurnAction;
      expect(play.cards.length, 1);
      expect(play.cards.first.face, CardFace.ace);
    });

    test(
      'plays when tactics policy filters all valid plays but pass is illegal',
      () async {
        final customAgent = SmartAiAgent(
          aiId,
          playTacticsPolicy: const ForceEmptyValidPlaysPolicy(),
        );
        final hand = [
          Card(CardFace.five, CardColor.red),
          Card(CardFace.king, CardColor.blue),
        ];

        final action = await customAgent.selectTurn(
          aiSnapshot(myHand: hand, deck: emptyDeck()),
        );

        expect(action, isA<PlayTurnAction>());
      },
    );

    test('prefers non-bomb plays', () async {
      final hand = [
        Card(CardFace.five, CardColor.red),
        Card(CardFace.five, CardColor.blue),
        Card(CardFace.five, CardColor.green),
        Card(CardFace.five, CardColor.black),
        Card(CardFace.ten, CardColor.red),
      ];
      final deckTurn = TichuTurn(TurnType.single, [
        Card(CardFace.three, CardColor.black),
      ]);
      final deck = DeckState(deckTurn, CardFace.none);
      deck.currentWinner = leftId;
      final snapshot = aiSnapshot(myHand: hand, deck: deck);

      final action = await agent.selectTurn(snapshot);
      expect(action, isA<PlayTurnAction>());
      final play = action as PlayTurnAction;
      // Should play the ten as a single instead of bombing with four 5s.
      expect(play.cards.length, 1);
    });

    test('plays phoenix pair to finish when legal', () async {
      final hand = [
        Card(CardFace.phoenix, CardColor.special),
        Card(CardFace.king, CardColor.red),
      ];
      final snapshot = aiSnapshot(myHand: hand, deck: emptyDeck());

      final action = await agent.selectTurn(snapshot);
      expect(action, isA<PlayTurnAction>());
      final play = action as PlayTurnAction;
      expect(play.cards.length, 2);
      expect(getTurn(play.cards).type, TurnType.pair);
    });
  });
}
