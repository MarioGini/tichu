import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/rules.dart';
import 'package:tichu/game/turn/tichu_data.dart';

Card _card(CardFace face, CardColor color) => Card(face, color);

void main() {
  group('beats', () {
    test('the Dragon beats a single', () {
      final deckTurn = TichuTurn(TurnType.single, [
        Card(CardFace.ten, CardColor.red),
      ]);
      final currentTurn = TichuTurn(TurnType.single, [
        Card(CardFace.dragon, CardColor.special),
      ]);

      expect(beats(currentTurn, deckTurn), isTrue);
    });
    test('a bomb beats a pair', () {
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

      expect(beats(currentTurn, deckTurn), isTrue);
    });
  });

  test('a play of cards that are not in the hand is illegal', () {
    final nine = _card(CardFace.nine, CardColor.red);
    for (final played in [
      _card(CardFace.eight, CardColor.red),
      // No card of the deck: an empty set of cards, which every hand holds.
      _card(CardFace.nine, CardColor.special),
      _card(CardFace.dragon, CardColor.red),
      _card(CardFace.none, CardColor.special),
    ]) {
      expect(
        legalTurn(DeckState.empty(), getTurn([played]), Hand([nine])),
        isNull,
        reason: '$played',
      );
    }
  });

  group('legalTurn and the wish', () {
    final four = TichuTurn(TurnType.single, [
      _card(CardFace.four, CardColor.blue),
    ]);
    final king = _card(CardFace.king, CardColor.black);
    final ace = _card(CardFace.ace, CardColor.red);
    final six = _card(CardFace.six, CardColor.green);

    test('a play that ignores a wish the hand can fulfil is illegal', () {
      final deck = DeckState(four, CardFace.ace);
      expect(legalTurn(deck, getTurn([six]), Hand([ace, six])), isNull);
      expect(legalTurn(deck, getTurn([ace]), Hand([ace, six])), isNotNull);
    });

    test('any play goes without a wish, or without the wished card', () {
      final phoenix = _card(CardFace.phoenix, CardColor.special);
      expect(
        legalTurn(
          DeckState(four, CardFace.none),
          getTurn([six]),
          Hand([ace, six]),
        ),
        isNotNull,
      );
      expect(
        legalTurn(
          DeckState(four, CardFace.ace),
          getTurn([six]),
          Hand([phoenix, six]),
        ),
        isNotNull,
      );
    });

    test('any play goes when the wished card does not beat the trick', () {
      final deck = DeckState(TichuTurn(TurnType.single, [king]), CardFace.four);
      expect(
        legalTurn(
          deck,
          getTurn([ace]),
          Hand([_card(CardFace.four, CardColor.red), ace]),
        ),
        isNotNull,
      );
    });
  });

  test('a single Phoenix beats the Ace by half a rank', () {
    final deck = DeckState(
      TichuTurn(TurnType.single, [_card(CardFace.ace, CardColor.blue)]),
      CardFace.none,
    );
    final phoenix = [_card(CardFace.phoenix, CardColor.special)];
    final turn = legalTurn(deck, getTurn(phoenix), Hand(phoenix))!;
    expect(turn.type, TurnType.single);
    expect(turn.value, deck.turn.value + 0.5);
  });

  // A client sends the Phoenix with a value (`CardDto`): the rules decide.
  group('legalTurn ignores a Phoenix value the rules do not allow', () {
    final lead = DeckState.empty();
    Card c(CardFace face, CardColor color) => Card(face, color);
    TichuTurn? play(DeckState deck, List<Card> cards) =>
        legalTurn(deck, getTurn(cards), Hand(cards));

    test('a pair is worth its natural card', () {
      final turn = play(lead, [
        c(CardFace.seven, CardColor.red),
        const Card.phoenix(9),
      ]);
      expect(turn!.type, TurnType.pair);
      expect(turn.value, 7);
    });

    test('a triplet is worth its natural cards', () {
      final turn = play(lead, [
        c(CardFace.seven, CardColor.red),
        c(CardFace.seven, CardColor.blue),
        const Card.phoenix(13),
      ]);
      expect(turn!.type, TurnType.triplet);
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
      expect(turn!.type, TurnType.straight);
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
      expect(turn!.type, TurnType.straight);
      expect(turn.value, 6);
    });

    test('a single takes its value from the trick', () {
      final nine = DeckState(
        TichuTurn(TurnType.single, [c(CardFace.nine, CardColor.red)]),
        CardFace.none,
      );
      expect(play(nine, [const Card.phoenix(20)])?.value, 9.5);
      expect(play(lead, [const Card.phoenix(20)])?.value, 1.5);
      final dragon = DeckState(
        TichuTurn(TurnType.single, [Card(CardFace.dragon, CardColor.special)]),
        CardFace.none,
      );
      expect(play(dragon, [const Card.phoenix(30)]), isNull);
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
      expect(turn!.type, TurnType.fullHouse);
      expect(turn.value, 3);
    });
  });

  group('wish as a bomb', () {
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

      expect(mustPlayWish(deck, Hand(cards)), true);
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

      expect(mustPlayWish(deck, Hand(cards)), false);
    });
  });
  group('wish on Single', () {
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
      expect(mustPlayWish(deck, Hand(cards)), false);
    });
    test('can play', () {
      const wish = CardFace.nine;
      final deck = DeckState(turn, wish);

      // The wish is higher than deck value and can be played.
      expect(mustPlayWish(deck, Hand(cards)), true);
    });
  });
  group('wish on special cards', () {
    const wish = CardFace.nine;
    final cards = <Card>[Card(CardFace.nine, CardColor.red)];
    test('play wish on dragon', () {
      final turn = TichuTurn(TurnType.single, [
        Card(CardFace.dragon, CardColor.special),
      ]);
      final deck = DeckState(turn, wish);

      expect(mustPlayWish(deck, Hand(cards)), false);
    });
    test('play wish on dog', () {
      final turn = TichuTurn(TurnType.dog, [
        Card(CardFace.dog, CardColor.special),
      ]);
      final deck = DeckState(turn, wish);

      expect(mustPlayWish(deck, Hand(cards)), true);
    });
  });
  group('wish on Pair', () {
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

      expect(mustPlayWish(deck, Hand(cards)), false);
    });
    test('can play', () {
      // We have two kings on our hand so wish can be fulfilled.
      const wish = CardFace.king;
      final deck = DeckState(turn, wish);

      expect(mustPlayWish(deck, Hand(cards)), true);
    });
    test('can play with phoenix', () {
      // The wish can be fulfilled by using the phoenix to form a pair.
      const wish = CardFace.seven;
      final deck = DeckState(turn, wish);

      expect(mustPlayWish(deck, Hand(cards)), true);
    });
  });

  group('wish on Triplet', () {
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

      expect(mustPlayWish(deck, Hand(cards)), false);
    });
    test('can play', () {
      // We have three kings on the hand and can fulfill wish.
      const wish = CardFace.king;
      final deck = DeckState(turn, wish);

      expect(mustPlayWish(deck, Hand(cards)), true);
    });
    test('can play with phoenix', () {
      // We have two jacks and the phoenix on the hand and can fulfill wish.
      const wish = CardFace.jack;
      final deck = DeckState(turn, wish);

      expect(mustPlayWish(deck, Hand(cards)), true);
    });
  });
  group('wish on Straight', () {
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

      expect(mustPlayWish(deck, Hand(cards)), true);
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

      expect(mustPlayWish(deck, Hand(phoenixGapCards)), true);
    });
    test('cannot play', () {
      const wish = CardFace.queen;
      final deck = DeckState(turn, wish);

      expect(mustPlayWish(deck, Hand(cards)), false);
    });
  });
  group('wish on PairStraight', () {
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

      expect(mustPlayWish(deck, Hand(cards)), true);
    });
  });
  group('wish on FullHouse', () {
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

      expect(mustPlayWish(deck, Hand(cards)), false);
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

      expect(mustPlayWish(deck, Hand(cards)), true);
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

      expect(mustPlayWish(deck, Hand(cards)), true);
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

      expect(mustPlayWish(deck, Hand(cards)), true);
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

      expect(mustPlayWish(deck, Hand(cards)), false);
    });
  });

  test('only ranks can be wished', () {
    expect(CardFace.values.where((face) => !face.isRank), [
      CardFace.none,
      CardFace.mahJong,
      CardFace.dragon,
      CardFace.phoenix,
      CardFace.dog,
    ]);
  });
}
