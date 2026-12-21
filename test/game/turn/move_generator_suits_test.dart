import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/card_identifiers.dart';
import 'package:tichu/game/turn/move_generator.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import 'move_generator_fixtures.dart';

/// What a play is, whatever its suits.
String _shape(TichuTurn turn) =>
    '${turn.type.name}:'
    '${(turn.cards.map((c) => '${c.face.name}${c.value}').toList()..sort()).join(',')}';

void main() {
  // A spade straight flush 3..7 and two more fives.
  final straightFlush = [
    for (final face in [
      CardFace.three,
      CardFace.four,
      CardFace.five,
      CardFace.six,
      CardFace.seven,
    ])
      Card(face, CardColor.black),
  ];
  final hand = [
    ...straightFlush,
    Card(CardFace.five, CardColor.red),
    Card(CardFace.five, CardColor.blue),
    Card(CardFace.phoenix, CardColor.special),
  ];
  final spadeFive = straightFlush[2];

  List<TichuTurn> fives(TurnType type) => [
    for (final turn in generateLegalTurns(emptyDeck(), hand))
      if (turn.type == type && turn.cards.any((c) => c.face == CardFace.five))
        turn,
  ];

  test('a single, pair or triplet keeps the straight-flush bomb', () {
    expect(fives(TurnType.single).single.cards, isNot(contains(spadeFive)));
    for (final pair in fives(TurnType.pair)) {
      expect(pair.cards, isNot(contains(spadeFive)));
    }
    // Pure pair and Phoenix pair.
    expect(fives(TurnType.pair), hasLength(2));
    // Pure triplet (needs the spade) and Phoenix triplet (does not).
    final triplets = fives(TurnType.triplet);
    expect(triplets, hasLength(2));
    final withPhoenix = triplets.singleWhere(
      (t) => t.cards.any((c) => c.face == CardFace.phoenix),
    );
    expect(withPhoenix.cards, isNot(contains(spadeFive)));
  });

  test('with every eight in a straight flush, the one that keeps a bomb', () {
    // Spades 3..8 and reds 4..8: the red eight ends the only red bomb, the
    // spade eight leaves spades 3..7.
    final twoFlushes = [
      for (final face in [
        CardFace.four,
        CardFace.five,
        CardFace.six,
        CardFace.seven,
        CardFace.eight,
      ])
        Card(face, CardColor.red),
      for (final face in [
        CardFace.three,
        CardFace.four,
        CardFace.five,
        CardFace.six,
        CardFace.seven,
        CardFace.eight,
      ])
        Card(face, CardColor.black),
    ];
    final eight = generateLegalTurns(emptyDeck(), twoFlushes).singleWhere(
      (t) => t.type == TurnType.single && t.cards.single.face == CardFace.eight,
    );
    expect(eight.cards.single.color, CardColor.black);
  });

  test('every play once by its shape, every shape of everySuit', () {
    final random = Random(7);
    for (var n = 0; n < 300; n++) {
      final cards = cardIdentifiers.values.toList()..shuffle(random);
      final dealt = cards.sublist(0, 14);
      for (final deck in [emptyDeck(), singleDeck(CardFace.five)]) {
        final turns = generateLegalTurns(deck, dealt);
        final shapes = turns.map(_shape).toList();
        expect(shapes.toSet(), hasLength(shapes.length));
        final all = generateLegalTurns(deck, dealt, everySuit: true);
        expect(shapes.toSet(), all.map(_shape).toSet());
      }
    }
  });
}
