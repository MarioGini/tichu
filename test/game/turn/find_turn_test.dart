import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/full_deck.dart';
import 'package:tichu/game/turn/rules.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import '../../utils/cards.dart';

void main() {
  // (the cards, what they are, the turn's cards, its value)
  for (final (text, type, played, value) in const [
    ('7b', TurnType.single, '7', 7),
    ('Ph8.5', TurnType.single, 'Ph8.5', 8.5),
    ('Dr', TurnType.single, 'Dr', 25),
    ('Dog', TurnType.dog, 'Dog', 1),
    ('5u 5r', TurnType.pair, '5 5', 5),
    ('5u Ph', TurnType.pair, 'Ph5 5', 5),
    ('5u 5r 5b', TurnType.triplet, '5 5 5', 5),
    ('5u 5r Ph', TurnType.triplet, 'Ph5 5 5', 5),
    ('9u 9r 9b 9g', TurnType.bomb, '9 9 9 9', 9),
    ('5u 5r 6b Ph', TurnType.pairStraight, 'Ph6 6 5 5', 6),
    ('8r 8g 9b 9u 10b 10r', TurnType.pairStraight, '10 10 9 9 8 8', 10),
    ('5b 5g 6u 6g 7r Ph', TurnType.pairStraight, 'Ph7 7 6 6 5 5', 7),
    ('5b 4g 3u 2u 1', TurnType.straight, '5 4 3 2 1', 5),
    ('10b Jb Qb Kg Au', TurnType.straight, 'A K Q J 10', 14),
    ('5b 6b 8g 9u Ph', TurnType.straight, '9 8 Ph7 6 5', 9),
    ('6b 7g 8g 9u Ph', TurnType.straight, 'Ph10 9 8 7 6', 10),
    ('Jb Qg Kg Au Ph', TurnType.straight, 'A K Q J Ph10', 14),
    ('6r 7r 8r 9r 10r', TurnType.bomb, '10 9 8 7 6', 30),
    ('6r 7r 8r 9r 10r Jr', TurnType.bomb, 'J 10 9 8 7 6', 51),
    ('6r 7r 8r 9r Ph', TurnType.straight, 'Ph10 9 8 7 6', 10),
    ('1 2r 3r 4r 5r', TurnType.straight, '5 4 3 2 1', 5),
    ('6b 6g 9b 9g 9r', TurnType.fullHouse, '9 9 9 6 6', 9),
    ('6b 6g 6r 9b 9g', TurnType.fullHouse, '6 6 6 9 9', 6),
    ('6b 6g 6r 9b Ph', TurnType.fullHouse, '6 6 6 Ph9 9', 6),
    // The Phoenix joins the higher pair unless it has a value.
    ('5b 5g Kr Kb Ph', TurnType.fullHouse, 'PhK K K 5 5', 13),
    ('5b 5g Kr Kb Ph5', TurnType.fullHouse, 'Ph5 5 5 K K', 5),
    // A value that makes no combination is not kept.
    ('5u Ph4', TurnType.pair, 'Ph5 5', 5),
    ('4u 4r Ph5', TurnType.triplet, 'Ph4 4 4', 4),
    ('5u Ph14', TurnType.pair, 'Ph5 5', 5),
    ('3b 4g 5u 6u Ph2', TurnType.straight, '6 5 4 3 Ph2', 6),
    // No combination.
    ('', TurnType.none, '', 0),
    ('5u 6r', TurnType.none, '', 0),
    ('Dr Ph', TurnType.none, '', 0),
    ('1 Ph', TurnType.none, '', 0),
    ('Dog 5u', TurnType.none, '', 0),
    ('9u 9r 9b Ph 9g', TurnType.none, '', 0),
    ('5u 5r 6b 7b', TurnType.none, '', 0),
    ('5u 5r 7b 7g', TurnType.none, '', 0),
    ('2b 3g 4u 6u 7b', TurnType.none, '', 0),
    ('2b 3g 6u 7b Ph5', TurnType.none, '', 0),
    ('1 3g 4u 6u 7b Ph', TurnType.none, '', 0),
    ('Jb Qb Kg Au Dr', TurnType.none, '', 0),
    ('Kb Kg Ku 1 Ph', TurnType.none, '', 0),
    ('1 Ph 2g 2u', TurnType.none, '', 0),
    ('5b 5g 6u 6g 7r Ph 8b', TurnType.none, '', 0),
    ('5u Ph5 Ph5', TurnType.none, '', 0),
    ('5u 5u', TurnType.none, '', 0),
  ]) {
    test('$text: ${type.name} $played', () {
      final random = Random(1);
      for (var i = 0; i < 5; i++) {
        final turn = getTurn(cards(text)..shuffle(random));
        expect(turn.type, type);
        expect(turn.value, value);
        final expected = played.replaceAll('PhK', 'Ph13');
        expect(ranks(turn.cards), expected);
      }
    });
  }

  test('any card list a client may send is read without throwing', () {
    // The engine reads a play before it checks that the hand holds it.
    final all = [
      ...fullDeck,
      Card(CardFace.none, CardColor.red),
      for (final face in CardFace.values) Card(face, CardColor.special),
      const Card.phoenix(7),
      const Card.phoenix(7.5),
    ];
    final random = Random(5);
    for (var i = 0; i < 20000; i++) {
      getTurn([
        for (var k = random.nextInt(9); k > 0; k--)
          all[random.nextInt(all.length)],
      ]);
    }
  });

  test('a longer straight flush beats a shorter, higher one', () {
    final tenToAce = getTurn(cards('10g Jg Qg Kg Ag'));
    final twoToSeven = getTurn(cards('2u 3u 4u 5u 6u 7u'));
    expect(beats(twoToSeven, tenToAce), isTrue);
    expect(beats(tenToAce, twoToSeven), isFalse);
  });
}
