import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/wish_logic.dart';

void main() {
  group('computeNextWish', () {
    const previousWish = CardFace.ten;
    test('no input wish', () {
      final currentTurn = TichuTurn(TurnType.single, [
        Card(CardFace.eight, CardColor.blue),
      ]);
      const inputWish = CardFace.none;

      expect(
        computeNextWish(previousWish, currentTurn, inputWish),
        previousWish,
      );
    });
    test('input wish fulfilled', () {
      final currentTurn = TichuTurn(TurnType.single, [
        Card(CardFace.ten, CardColor.blue),
      ]);
      const inputWish = CardFace.none;

      expect(
        computeNextWish(previousWish, currentTurn, inputWish),
        CardFace.none,
      );
    });
    test('new input wish', () {
      final currentTurn = TichuTurn(TurnType.single, [
        Card(CardFace.ten, CardColor.blue),
      ]);
      const inputWish = CardFace.king;

      expect(computeNextWish(CardFace.none, currentTurn, inputWish), inputWish);
    });
  });
  group('haveValidWishBomb', () {
    final cards = [
      Card(CardFace.eight, CardColor.black),
      Card(CardFace.eight, CardColor.green),
      Card(CardFace.eight, CardColor.red),
      Card(CardFace.eight, CardColor.blue),
    ];
    test('quartet wish bomb', () {
      const wish = CardFace.eight;
      final turn = TichuTurn(TurnType.single, [
        Card(CardFace.ten, CardColor.blue),
      ]);
      final deck = DeckState(turn, wish);

      expect(haveValidWishBomb(deck, cards), true);
    });
    test('no wish bomb', () {
      const wish = CardFace.eight;
      final turn = TichuTurn(TurnType.bomb, [
        Card(CardFace.nine, CardColor.black),
        Card(CardFace.nine, CardColor.green),
        Card(CardFace.nine, CardColor.red),
        Card(CardFace.nine, CardColor.blue),
      ]);
      final deck = DeckState(turn, wish);

      expect(haveValidWishBomb(deck, cards), false);
    });
  });
  group('mahJong', () {
    final deckTurn = TichuTurn(TurnType.single, [
      Card(CardFace.eight, CardColor.black),
    ]);
    test('no wish present', () {
      final deck = DeckState(deckTurn, CardFace.none);
      final selectedTurn = TichuTurn(TurnType.single, [
        Card(CardFace.king, CardColor.black),
      ]);
      final cards = <Card>[
        Card(CardFace.four, CardColor.green),
        Card(CardFace.phoenix, CardColor.special),
        Card(CardFace.seven, CardColor.red),
        Card(CardFace.nine, CardColor.black),
      ];

      expect(mahJong(deck, selectedTurn, cards), false);
    });
    test('wish card not available', () {
      final deck = DeckState(deckTurn, CardFace.ace);
      final selectedTurn = TichuTurn(TurnType.single, [
        Card(CardFace.king, CardColor.black),
      ]);
      final cards = <Card>[
        Card(CardFace.four, CardColor.green),
        Card(CardFace.phoenix, CardColor.special),
        Card(CardFace.seven, CardColor.red),
        Card(CardFace.nine, CardColor.black),
      ];

      expect(mahJong(deck, selectedTurn, cards), false);
    });
    test('wish fulfilled by selected turn', () {
      final deck = DeckState(deckTurn, CardFace.ace);
      final selectedTurn = TichuTurn(TurnType.single, [
        Card(CardFace.ace, CardColor.black),
      ]);
      final cards = <Card>[
        Card(CardFace.ace, CardColor.black),
        Card(CardFace.four, CardColor.green),
        Card(CardFace.phoenix, CardColor.special),
        Card(CardFace.seven, CardColor.red),
        Card(CardFace.nine, CardColor.black),
      ];

      expect(mahJong(deck, selectedTurn, cards), false);
    });
    test('could play wish', () {
      final deck = DeckState(deckTurn, CardFace.ace);
      final selectedTurn = TichuTurn(TurnType.single, [
        Card(CardFace.nine, CardColor.black),
      ]);
      final cards = <Card>[
        Card(CardFace.ace, CardColor.black),
        Card(CardFace.four, CardColor.green),
        Card(CardFace.phoenix, CardColor.special),
        Card(CardFace.seven, CardColor.red),
        Card(CardFace.nine, CardColor.black),
      ];

      expect(mahJong(deck, selectedTurn, cards), true);
    });
  });
  group('canPlayWishOnSingle', () {
    final cards = [
      Card(CardFace.four, CardColor.green),
      Card(CardFace.phoenix, CardColor.special),
      Card(CardFace.seven, CardColor.red),
      Card(CardFace.nine, CardColor.black),
    ];
    final turn = TichuTurn(TurnType.single, [
      Card(CardFace.five, CardColor.black),
    ]);
    test('cannot play', () {
      const wish = CardFace.four;
      final deck = DeckState(turn, wish);

      // The wish is lower than currently played card.
      expect(cards.any((element) => element.face == wish), true);
      expect(canPlayWish(deck, cards), false);
    });
    test('can play', () {
      const wish = CardFace.nine;
      final deck = DeckState(turn, wish);

      // The wish is higher than deck value and can be played.
      expect(cards.any((element) => element.face == wish), true);
      expect(canPlayWish(deck, cards), true);
    });
  });
  group('canPlayWishSpecialTurnTypes', () {
    const wish = CardFace.nine;
    final cards = <Card>[Card(CardFace.nine, CardColor.red)];
    test('play wish on dragon', () {
      final turn = TichuTurn(TurnType.single, [
        Card(CardFace.dragon, CardColor.special),
      ]);
      final deck = DeckState(turn, wish);

      expect(cards.any((element) => element.face == wish), true);
      expect(canPlayWish(deck, cards), false);
    });
    test('play wish on dog', () {
      final turn = TichuTurn(TurnType.dog, [
        Card(CardFace.dog, CardColor.special),
      ]);
      final deck = DeckState(turn, wish);

      expect(cards.any((element) => element.face == wish), true);
      expect(canPlayWish(deck, cards), true);
    });
  });
  group('canPlayWishOnPair', () {
    final cards = [
      Card(CardFace.five, CardColor.green),
      Card(CardFace.seven, CardColor.red),
      Card(CardFace.phoenix, CardColor.special),
      Card(CardFace.king, CardColor.black),
      Card(CardFace.king, CardColor.green),
    ];
    final turn = TichuTurn(TurnType.pair, [
      Card(CardFace.five, CardColor.red),
      Card(CardFace.five, CardColor.black),
    ]);

    test('cannot play', () {
      // The wish has the same value as the current deck so it cannot be
      // fulfilled.
      const wish = CardFace.five;
      final deck = DeckState(turn, wish);

      expect(cards.any((element) => element.face == wish), true);
      expect(canPlayWish(deck, cards), false);
    });
    test('can play', () {
      // We have two kings on our hand so wish can be fulfilled.
      const wish = CardFace.king;
      final deck = DeckState(turn, wish);

      expect(cards.any((element) => element.face == wish), true);
      expect(canPlayWish(deck, cards), true);
    });
    test('can play with phoenix', () {
      // The wish can be fulfilled by using the phoenix to form a pair.
      const wish = CardFace.seven;
      final deck = DeckState(turn, wish);

      expect(cards.any((element) => element.face == wish), true);
      expect(canPlayWish(deck, cards), true);
    });
  });

  group('canPlayWishOnTriplet', () {
    final cards = [
      Card(CardFace.five, CardColor.green),
      Card(CardFace.seven, CardColor.red),
      Card(CardFace.nine, CardColor.red),
      Card(CardFace.jack, CardColor.red),
      Card(CardFace.jack, CardColor.green),
      Card(CardFace.phoenix, CardColor.special),
      Card(CardFace.king, CardColor.black),
      Card(CardFace.king, CardColor.green),
      Card(CardFace.king, CardColor.red),
    ];
    final turn = TichuTurn(TurnType.triplet, [
      Card(CardFace.seven, CardColor.red),
      Card(CardFace.seven, CardColor.black),
      Card(CardFace.seven, CardColor.green),
    ]);
    test('cannot play', () {
      // We have only one nine and cannot fulfill wish.
      const wish = CardFace.nine;
      final deck = DeckState(turn, wish);

      expect(cards.any((element) => element.face == wish), true);
      expect(canPlayWish(deck, cards), false);
    });
    test('can play', () {
      // We have three kings on the hand and can fulfill wish.
      const wish = CardFace.king;
      final deck = DeckState(turn, wish);

      expect(cards.any((element) => element.face == wish), true);
      expect(canPlayWish(deck, cards), true);
    });
    test('can play with phoenix', () {
      // We have two jacks and the phoenix on the hand and can fulfill wish.
      const wish = CardFace.jack;
      final deck = DeckState(turn, wish);

      expect(cards.any((element) => element.face == wish), true);
      expect(canPlayWish(deck, cards), true);
    });
  });
  group('canPlayWishOnStraight', () {
    final cards = <Card>[
      Card(CardFace.five, CardColor.green),
      Card(CardFace.phoenix, CardColor.special),
      Card(CardFace.seven, CardColor.red),
      Card(CardFace.eight, CardColor.green),
      Card(CardFace.nine, CardColor.red),
      Card(CardFace.queen, CardColor.red),
    ];
    final turn = TichuTurn(TurnType.straight, [
      Card(CardFace.mahJong, CardColor.special),
      Card(CardFace.two, CardColor.blue),
      Card(CardFace.three, CardColor.blue),
      Card(CardFace.four, CardColor.black),
      Card(CardFace.five, CardColor.red),
    ]);
    test('can play', () {
      const wish = CardFace.eight;
      final deck = DeckState(turn, wish);

      expect(canPlayWish(deck, cards), true);
    });
    test('can play with phoenix gap', () {
      const wish = CardFace.seven;
      final deckTurn = TichuTurn(TurnType.straight, [
        Card(CardFace.three, CardColor.red),
        Card(CardFace.four, CardColor.green),
        Card(CardFace.five, CardColor.blue),
        Card(CardFace.six, CardColor.black),
        Card(CardFace.seven, CardColor.red),
      ]);
      final deck = DeckState(deckTurn, wish);
      final phoenixGapCards = <Card>[
        Card(CardFace.five, CardColor.green),
        Card(CardFace.seven, CardColor.red),
        Card(CardFace.eight, CardColor.green),
        Card(CardFace.nine, CardColor.red),
        Card(CardFace.phoenix, CardColor.special),
      ];

      expect(canPlayWish(deck, phoenixGapCards), true);
    });
    test('cannot play', () {
      const wish = CardFace.queen;
      final deck = DeckState(turn, wish);

      expect(canPlayWish(deck, cards), false);
    });
  });
  group('canPlayWishOnPairStraight', () {
    final turn = TichuTurn(TurnType.pairStraight, [
      Card(CardFace.five, CardColor.red),
      Card(CardFace.five, CardColor.black),
      Card(CardFace.six, CardColor.black),
      Card(CardFace.six, CardColor.green),
    ]);
    test('can play with phoenix pair straight', () {
      const wish = CardFace.eight;
      final cards = <Card>[
        Card(CardFace.eight, CardColor.red),
        Card(CardFace.eight, CardColor.black),
        Card(CardFace.nine, CardColor.red),
        Card(CardFace.phoenix, CardColor.special),
      ];
      final deck = DeckState(turn, wish);

      expect(cards.any((card) => card.face == wish), true);
      expect(canPlayWish(deck, cards), true);
    });
  });
  group('canPlayWishOnFullHouse', () {
    const wish = CardFace.nine;
    final turn = TichuTurn(TurnType.fullHouse, [
      Card(CardFace.seven, CardColor.red),
      Card(CardFace.seven, CardColor.black),
      Card(CardFace.seven, CardColor.green),
      Card(CardFace.five, CardColor.green),
      Card(CardFace.five, CardColor.red),
    ]);
    test('cannot play triplet and phoenix', () {
      final cards = <Card>[
        Card(CardFace.nine, CardColor.red),
        Card(CardFace.nine, CardColor.black),
        Card(CardFace.nine, CardColor.green),
        Card(CardFace.phoenix, CardColor.special),
      ];
      final deck = DeckState(turn, wish);

      expect(cards.any((card) => card.face == wish), true);
      expect(canPlayWish(deck, cards), false);
    });
    test('can play triplet single and phoenix', () {
      final cards = <Card>[
        Card(CardFace.eight, CardColor.red),
        Card(CardFace.eight, CardColor.black),
        Card(CardFace.eight, CardColor.green),
        Card(CardFace.nine, CardColor.green),
        Card(CardFace.jack, CardColor.green),
        Card(CardFace.phoenix, CardColor.special),
      ];
      final deck = DeckState(turn, wish);

      expect(cards.any((element) => element.face == wish), true);
      expect(canPlayWish(deck, cards), true);
    });
    test('can play two pairs and phoenix', () {
      final cards = <Card>[
        Card(CardFace.nine, CardColor.green),
        Card(CardFace.nine, CardColor.black),
        Card(CardFace.jack, CardColor.green),
        Card(CardFace.jack, CardColor.black),
        Card(CardFace.phoenix, CardColor.special),
      ];
      final deck = DeckState(turn, wish);

      expect(cards.any((element) => element.face == wish), true);
      expect(canPlayWish(deck, cards), true);
    });
    test('can play without phoenix', () {
      final cards = <Card>[
        Card(CardFace.nine, CardColor.green),
        Card(CardFace.nine, CardColor.black),
        Card(CardFace.nine, CardColor.red),
        Card(CardFace.jack, CardColor.green),
        Card(CardFace.jack, CardColor.black),
        Card(CardFace.six, CardColor.red),
      ];
      final deck = DeckState(turn, wish);

      expect(cards.any((element) => element.face == wish), true);
      expect(canPlayWish(deck, cards), true);
    });
    test('cannot play without phoenix', () {
      final cards = <Card>[
        Card(CardFace.nine, CardColor.green),
        Card(CardFace.nine, CardColor.black),
        Card(CardFace.jack, CardColor.green),
        Card(CardFace.jack, CardColor.black),
        Card(CardFace.six, CardColor.red),
      ];
      final deck = DeckState(turn, wish);

      expect(cards.any((element) => element.face == wish), true);
      expect(canPlayWish(deck, cards), false);
    });
  });

  group('isWishableFace', () {
    test('accepts standard card faces', () {
      expect(isWishableFace(CardFace.ace), isTrue);
      expect(isWishableFace(CardFace.two), isTrue);
      expect(isWishableFace(CardFace.ten), isTrue);
    });

    test('rejects special faces', () {
      expect(isWishableFace(CardFace.dragon), isFalse);
      expect(isWishableFace(CardFace.phoenix), isFalse);
      expect(isWishableFace(CardFace.dog), isFalse);
      expect(isWishableFace(CardFace.mahJong), isFalse);
      expect(isWishableFace(CardFace.none), isFalse);
    });
  });

  group('defaultWishFaceFromSchupf', () {
    test('uses the card schupfed to opponent 1 (toLeft)', () {
      final wish = defaultWishFaceFromSchupf(
        toLeft: Card(CardFace.three, CardColor.red),
        toPartner: Card(CardFace.jack, CardColor.blue),
        toRight: Card(CardFace.ace, CardColor.green),
      );
      expect(wish, CardFace.three);
    });

    test('returns null when no opponent 1 schupf card', () {
      final wish = defaultWishFaceFromSchupf(
        toLeft: null,
        toPartner: Card(CardFace.ten, CardColor.red),
        toRight: Card(CardFace.king, CardColor.black),
      );
      expect(wish, isNull);
    });
  });
}
