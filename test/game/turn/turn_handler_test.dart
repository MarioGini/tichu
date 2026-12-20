import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/turn_handler.dart';

void main() {
  group('validTurn', () {
    test('dragonOnSingleTest', () {
      final deckTurn = TichuTurn(TurnType.single, [
        Card(CardFace.ten, CardColor.red),
      ]);
      final currentTurn = TichuTurn(TurnType.single, [
        Card(CardFace.dragon, CardColor.special),
      ]);

      expect(validTurn(deckTurn, currentTurn), true);
    });
    test('bombPairTest', () {
      final deckTurn = TichuTurn(TurnType.pair, [
        Card(CardFace.ten, CardColor.red),
        Card(CardFace.ten, CardColor.blue),
      ]);
      final currentTurn = TichuTurn(TurnType.bomb, [
        Card(CardFace.eight, CardColor.red),
        Card(CardFace.eight, CardColor.black),
        Card(CardFace.eight, CardColor.green),
        Card(CardFace.eight, CardColor.blue),
      ]);

      expect(validTurn(deckTurn, currentTurn), true);
    });
  });

  group('handleTurn wish enforcement', () {
    test('rejects play that ignores fulfillable wish', () {
      final handler = TurnHandler();
      final deck = DeckState(
        TichuTurn(TurnType.single, [Card(CardFace.four, CardColor.blue)]),
        CardFace.ace,
      );
      final hand = <Card>[
        Card(CardFace.ace, CardColor.red),
        Card(CardFace.six, CardColor.green),
      ];
      final selected = <Card>[Card(CardFace.six, CardColor.green)];

      final updated = handler.handleTurn(
        deck,
        selected,
        CardFace.none,
        hand: hand,
      );

      expect(updated.turn, TichuTurn.invalid());
    });

    test('allows play when wish cannot be fulfilled', () {
      final handler = TurnHandler();
      final deck = DeckState(
        TichuTurn(TurnType.single, [Card(CardFace.king, CardColor.black)]),
        CardFace.four,
      );
      final hand = <Card>[
        Card(CardFace.four, CardColor.red),
        Card(CardFace.ace, CardColor.green),
      ];
      final selected = <Card>[Card(CardFace.ace, CardColor.green)];

      final updated = handler.handleTurn(
        deck,
        selected,
        CardFace.none,
        hand: hand,
      );

      expect(updated.turn, isNot(TichuTurn.invalid()));
    });
  });

  group('handleTurn recognizes triplet/full house plays', () {
    test('accepts triplet on empty deck', () {
      final handler = TurnHandler();
      final deck = DeckState(
        TichuTurn(TurnType.empty, const []),
        CardFace.none,
      );
      final selected = <Card>[
        Card(CardFace.queen, CardColor.red),
        Card(CardFace.queen, CardColor.blue),
        Card(CardFace.queen, CardColor.green),
      ];

      final updated = handler.handleTurn(
        deck,
        selected,
        CardFace.none,
        hand: List<Card>.from(selected),
      );

      expect(updated.turn, isNot(TichuTurn.invalid()));
      expect(updated.turn.type, TurnType.triplet);
    });

    test('accepts full house on empty deck', () {
      final handler = TurnHandler();
      final deck = DeckState(
        TichuTurn(TurnType.empty, const []),
        CardFace.none,
      );
      final selected = <Card>[
        Card(CardFace.queen, CardColor.red),
        Card(CardFace.queen, CardColor.blue),
        Card(CardFace.queen, CardColor.green),
        Card(CardFace.king, CardColor.red),
        Card(CardFace.king, CardColor.blue),
      ];

      final updated = handler.handleTurn(
        deck,
        selected,
        CardFace.none,
        hand: List<Card>.from(selected),
      );

      expect(updated.turn, isNot(TichuTurn.invalid()));
      expect(updated.turn.type, TurnType.fullHouse);
    });

    test('accepts pair with phoenix on empty deck', () {
      final handler = TurnHandler();
      final deck = DeckState(
        TichuTurn(TurnType.empty, const []),
        CardFace.none,
      );
      final selected = <Card>[
        Card(CardFace.queen, CardColor.red),
        const Card.phoenix(2),
      ];

      final updated = handler.handleTurn(
        deck,
        selected,
        CardFace.none,
        hand: List<Card>.from(selected),
      );

      expect(updated.turn, isNot(TichuTurn.invalid()));
      expect(updated.turn.type, TurnType.pair);
    });
  });

  group('handleTurn phoenix single behavior', () {
    test('phoenix single beats ace', () {
      final handler = TurnHandler();
      final deck = DeckState(
        TichuTurn(TurnType.single, [Card(CardFace.ace, CardColor.blue)]),
        CardFace.none,
      );
      final selected = <Card>[Card(CardFace.phoenix, CardColor.special)];

      final updated = handler.handleTurn(
        deck,
        selected,
        CardFace.none,
        hand: List<Card>.from(selected),
      );

      expect(updated.turn, isNot(TichuTurn.invalid()));
      expect(updated.turn.type, TurnType.single);
      expect(updated.turn.value, deck.turn.value + 0.5);
    });

    test('phoenix single cannot beat dragon', () {
      final handler = TurnHandler();
      final deck = DeckState(
        TichuTurn(TurnType.single, [Card(CardFace.dragon, CardColor.special)]),
        CardFace.none,
      );
      final selected = <Card>[Card(CardFace.phoenix, CardColor.special)];

      final updated = handler.handleTurn(
        deck,
        selected,
        CardFace.none,
        hand: List<Card>.from(selected),
      );

      expect(updated.turn, TichuTurn.invalid());
    });
  });
  // A client sends the Phoenix with a value (`CardDto`): the rules decide.
  group('handleTurn ignores a Phoenix value the rules do not allow', () {
    final handler = TurnHandler();
    final lead = DeckState(TichuTurn(TurnType.empty, const []), CardFace.none);
    Card c(CardFace face, CardColor color) => Card(face, color);
    TichuTurn play(DeckState deck, List<Card> cards) =>
        handler.handleTurn(deck, cards, CardFace.none, hand: [...cards]).turn;

    test('a pair is worth its natural card', () {
      final turn = play(lead, [
        c(CardFace.seven, CardColor.red),
        const Card.phoenix(9),
      ]);
      expect(turn.type, TurnType.pair);
      expect(turn.value, 7);
    });

    test('a triplet is worth its natural cards', () {
      final turn = play(lead, [
        c(CardFace.seven, CardColor.red),
        c(CardFace.seven, CardColor.blue),
        const Card.phoenix(13),
      ]);
      expect(turn.type, TurnType.triplet);
      expect(turn.value, 7);
    });

    test('a straight does not go above the Ace', () {
      final turn = play(lead, [
        c(CardFace.jack, CardColor.red),
        c(CardFace.queen, CardColor.blue),
        c(CardFace.king, CardColor.green),
        c(CardFace.ace, CardColor.black),
        const Card.phoenix(15),
      ]);
      expect(turn.type, TurnType.straight);
      expect(turn.value, 14);
    });

    test('a straight does not go below the Two', () {
      final turn = play(lead, [
        c(CardFace.two, CardColor.red),
        c(CardFace.three, CardColor.blue),
        c(CardFace.four, CardColor.green),
        c(CardFace.five, CardColor.black),
        const Card.phoenix(1),
      ]);
      expect(turn.type, TurnType.straight);
      expect(turn.value, 6);
    });

    test('a single takes its value from the trick', () {
      final nine = DeckState(
        TichuTurn(TurnType.single, [c(CardFace.nine, CardColor.red)]),
        CardFace.none,
      );
      expect(play(nine, [const Card.phoenix(20)]).value, 9.5);
      expect(play(lead, [const Card.phoenix(20)]).value, 1.5);
      final dragon = DeckState(
        TichuTurn(TurnType.single, [Card(CardFace.dragon, CardColor.special)]),
        CardFace.none,
      );
      expect(play(dragon, [const Card.phoenix(30)]), TichuTurn.invalid());
    });

    test('a legal value is kept', () {
      // Two pairs and the Phoenix: the lower full house when asked for.
      final turn = play(lead, [
        c(CardFace.three, CardColor.red),
        c(CardFace.three, CardColor.blue),
        c(CardFace.king, CardColor.green),
        c(CardFace.king, CardColor.black),
        const Card.phoenix(3),
      ]);
      expect(turn.type, TurnType.fullHouse);
      expect(turn.value, 3);
    });
  });
  // Regression: checking whether the wish could be played on a straight,
  // pair straight or full house used to strip Dragon/Dog from the live hand.
  group('handleTurn does not mutate the hand', () {
    final handler = TurnHandler();
    Card c(CardFace face, CardColor color) => Card(face, color);

    void expectHandUnchanged({
      required TichuTurn deckTurn,
      required List<Card> play,
    }) {
      final hand = <Card>[
        ...play,
        c(CardFace.seven, CardColor.blue),
        c(CardFace.dragon, CardColor.special),
        c(CardFace.dog, CardColor.special),
      ];
      final before = List<Card>.of(hand);

      final updated = handler.handleTurn(
        DeckState(deckTurn, CardFace.seven),
        play,
        CardFace.none,
        hand: hand,
      );

      expect(updated.turn, isNot(TichuTurn.invalid()));
      expect(hand, before);
    }

    test('full house on table with unfulfillable wish', () {
      expectHandUnchanged(
        deckTurn: TichuTurn(TurnType.fullHouse, [
          c(CardFace.three, CardColor.black),
          c(CardFace.three, CardColor.green),
          c(CardFace.three, CardColor.red),
          c(CardFace.two, CardColor.black),
          c(CardFace.two, CardColor.green),
        ]),
        play: [
          c(CardFace.nine, CardColor.black),
          c(CardFace.nine, CardColor.green),
          c(CardFace.nine, CardColor.red),
          c(CardFace.four, CardColor.black),
          c(CardFace.four, CardColor.green),
        ],
      );
    });

    test('straight on table with unfulfillable wish', () {
      expectHandUnchanged(
        deckTurn: TichuTurn(TurnType.straight, [
          c(CardFace.six, CardColor.black),
          c(CardFace.five, CardColor.green),
          c(CardFace.four, CardColor.red),
          c(CardFace.three, CardColor.black),
          c(CardFace.two, CardColor.green),
        ]),
        play: [
          c(CardFace.king, CardColor.black),
          c(CardFace.queen, CardColor.green),
          c(CardFace.jack, CardColor.red),
          c(CardFace.ten, CardColor.black),
          c(CardFace.nine, CardColor.green),
        ],
      );
    });

    test('pair straight on table with unfulfillable wish', () {
      expectHandUnchanged(
        deckTurn: TichuTurn(TurnType.pairStraight, [
          c(CardFace.three, CardColor.black),
          c(CardFace.three, CardColor.green),
          c(CardFace.two, CardColor.red),
          c(CardFace.two, CardColor.black),
        ]),
        play: [
          c(CardFace.queen, CardColor.black),
          c(CardFace.queen, CardColor.green),
          c(CardFace.jack, CardColor.red),
          c(CardFace.jack, CardColor.black),
        ],
      );
    });
  });
}
