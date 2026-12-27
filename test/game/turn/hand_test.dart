import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/turn/full_deck.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import '../../utils/cards.dart';

void main() {
  test('lists its cards by face and colour, whatever order they came in', () {
    expect(hand('Dog Ph Au 5u Dr 5b 1').cards, cards('1 5b 5u Au Dr Ph Dog'));
  });

  test('holds a card once, and only cards of the deck', () {
    expect(hand('5b 5b 5u'), hasLength(2));
    final stray = [
      Card(CardFace.five, CardColor.special),
      Card(CardFace.dragon, CardColor.red),
      Card(CardFace.none, CardColor.special),
    ];
    expect(Hand(stray), isEmpty);
  });

  test(
    'gains and loses cards; taking one it does not hold changes nothing',
    () {
      final before = hand('5b 5u 10g');
      expect(before.plus(cards('Dr')), hand('5b 5u 10g Dr'));
      expect(before.minus(cards('5b')), hand('5u 10g'));
      expect(before.minus(cards('5r')), before);
      expect(before, hand('5b 5u 10g'));
    },
  );

  test('knows the Phoenix whatever it stands for', () {
    final phoenix = hand('Ph1.5 10g');
    expect(phoenix.contains(card('Ph6.5')), isTrue);
    expect(phoenix.minus(cards('Ph9')), hand('10g'));
    expect(phoenix, hand('Ph 10g'));
  });

  test('counts faces and ranks', () {
    final it = hand('1 5b 5u 7b 7g 7r 9b 9g 9r 9u Ph Dog');
    expect(it.count(CardFace.seven), 3);
    expect(it.count(CardFace.dog), 1);
    expect(it.holds(CardFace.mahJong), isTrue);
    expect(it.holds(CardFace.dragon), isFalse);
    expect(it.holds(CardFace.none), isFalse);
    expect(it.colorsOf(7), 7);
    expect(it.atLeast(1), 1 << 5 | 1 << 7 | 1 << 9);
    expect(it.atLeast(2), it.atLeast(1));
    expect(it.atLeast(3), 1 << 7 | 1 << 9);
    expect(it.atLeast(4), 1 << 9);
  });

  test('knows its bombs', () {
    bool bomb(String text) => hand(text).hasBomb;
    expect(bomb('8b 8g 8r 8u Jb'), isTrue);
    expect(bomb('6r 7r 8r 9r 10r'), isTrue);
    expect(bomb('6r 7r 8r 9r 10u'), isFalse);
    expect(bomb('8b 8g 8r Ph'), isFalse);
    expect(bomb('1 2r 3r 4r 5r Ph'), isFalse);
  });

  test('halves of the deck: the rest, the union and the key', () {
    final random = Random(1);
    final keys = <(int, int)>{};
    for (var i = 0; i < 500; i++) {
      final deck = [...fullDeck]..shuffle(random);
      final n = random.nextInt(57);
      final half = Hand(deck.take(n));
      final other = Hand(deck.skip(n));
      expect(half, hasLength(n));
      expect(half.rest, other);
      expect(half | other, hasLength(56));
      expect(half == other, isFalse);
      expect(half.key1 >= 0 && half.key1 < 1 << 28, isTrue);
      expect(half.key2 >= 0 && half.key2 < 1 << 28, isTrue);
      if (n > 5 && n < 51) keys.add((half.key1, half.key2));
    }
    for (final card in fullDeck) {
      expect(keys.add((Hand([card]).key1, Hand([card]).key2)), isTrue);
    }
  });
}
