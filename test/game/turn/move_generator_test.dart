import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/full_deck.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/move_generator.dart';
import 'package:tichu/game/turn/rules.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import '../../utils/cards.dart';

/// What a play is, whatever its suits. (The generator lists the Dog as a
/// single.)
String _shape(TichuTurn turn) => holdsFace(turn.cards, CardFace.dog)
    ? 'Dog'
    : '${turn.type.name} ${turn.value}: ${ranks(turn.cards)}';

DeckState _trick(String text, {CardFace wish = CardFace.none}) => text.isEmpty
    ? DeckState.empty(wish)
    : DeckState(getTurn(cards(text)), wish);

void main() {
  // (the trick, the hand, the plays in their order)
  for (final (trick, held, plays) in const [
    ('', '', <String>[]),
    ('', '1 2r Dr Dog', ['1', '2', 'Dr', 'Dog']),
    ('', '5r Ph', ['5', 'Ph1.5', 'Ph5 5']),
    ('', '7r 7u 7g', ['7', '7 7', '7 7 7']),
    ('', '7r 7u 7g 7b', ['7', '7 7', '7 7 7', '7 7 7 7']),
    ('', '1 Ph', ['1', 'Ph1.5']),
    ('', 'Dr Ph', ['Dr', 'Ph1.5']),
    ('', '4r 5u 6g 7b 8r', ['4', '5', '6', '7', '8', '8 7 6 5 4']),
    // A straight in one suit is only a bomb, unless another suit breaks it.
    ('5b', '6g 7g 8g 9g 10g', ['6', '7', '8', '9', '10', '10 9 8 7 6']),
    ('2b 3g 4u 5u 6b', '6g 7g 8g 9g 10g', ['10 9 8 7 6']),
    ('2b 3g 4u 5u 6b', '6g 7g 8g 8r 9g 10g', ['10 9 8 7 6', '10 9 8 7 6']),
    ('Dog', '5r 10u', ['5', '10']),
    ('5b', '3r 8u Kg', ['8', 'K']),
    ('Ab', '3r Ph', ['Ph14.5']),
    ('Dr', '3r Ph', <String>[]),
    ('Dr', '3r 2b 2g 2u 2r', ['2 2 2 2']),
    ('Ab', '2r 3u', <String>[]),
    ('5b 5g', '3r 3u Kg Kb', ['K K']),
    ('5b 5g', '9r 9u Ph', ['9 9', 'Ph9 9']),
    ('5b 5g 5r', '9r 9u Ph', ['Ph9 9 9']),
    ('4r 5u 6g 7b 8r', '5r 6u 7g 8b 9r 10u', ['10 9 8 7 6', '9 8 7 6 5']),
    ('4r 5u 6g 7b 8r', 'Jb Qg Kg Au Ph', ['A K Q J Ph10']),
    ('5r 5u 4r 4u', '6r 6u 7r 7u 8r', ['7 7 6 6']),
    ('5r 5u 4r 4u', '6r 6u 7r 7u 8r Ph', ['Ph8 8 7 7', '7 7 6 6']),
    ('2r 2u 3r 3u', '1 Ph 2g 2b 3g', <String>[]),
    ('5r 5u 5g 7r 7u', '6r 6u 6g 9r 9u', ['6 6 6 9 9']),
    ('5r 5u 5g 7r 7u', '6r 6u 6g 9r Ph', ['6 6 6 Ph9 9']),
    ('5r 5u 5g 7r 7u', '6r 6u 6g 1 Ph', <String>[]),
    // Of two pairs and the Phoenix only the higher triplet.
    ('2r 2u 2g 7r 7u', '6r 6u 9r 9u Ph', ['Ph9 9 9 6 6']),
    // Four of a kind gives a triplet, never six cards.
    ('2r 2u 2g 7r 7u', '8r 8u 8g 8b 4r 4u', ['8 8 8 4 4', '8 8 8 8']),
    ('5r 5u 5g 5b', '9r 9u 9g 9b 3r 3u 3g 3b', ['9 9 9 9']),
    ('9r 9u 9g 9b', '2r 3r 4r 5r 6r', ['6 5 4 3 2']),
    ('2r 3r 4r 5r 6r', '9r 9u 9g 9b', <String>[]),
  ]) {
    test('on ${trick.isEmpty ? 'a lead' : trick}: $held', () {
      final turns = generateLegalTurns(_trick(trick), hand(held));
      expect(turns.map((turn) => ranks(turn.cards)), plays);
    });
  }

  test('a wish leaves only the plays that keep it, if there are any', () {
    List<String> plays(String trick, String held) => [
      for (final turn in generateLegalTurns(
        _trick(trick, wish: CardFace.eight),
        hand(held),
      ))
        ranks(turn.cards),
    ];
    expect(plays('5b', '6r 8u Kg'), ['8']);
    expect(plays('9b', '6r 8u Kg'), ['K']);
    expect(plays('5b', '6r Kg'), ['6', 'K']);
  });

  group('every subset of the hand that beats the trick is offered', () {
    // By shape. Left out on purpose: the lower triplet of two pairs and the
    // Phoenix, a Phoenix in more than three cards that stands for one the
    // hand has, and the straight flushes inside a longer one.
    Set<String> subsets(List<Card> held, DeckState deck) {
      final shapes = <String>{};
      final inHand = Hand(held);
      for (var set = 1; set < 1 << held.length; set++) {
        final chosen = [
          for (var i = 0; i < held.length; i++)
            if (set & (1 << i) != 0) held[i],
        ];
        final at = chosen.indexWhere((c) => c.face == CardFace.phoenix);
        for (var v = 2.0; v <= (at < 0 || chosen.length == 1 ? 2 : 14); v++) {
          if (at >= 0) chosen[at] = Card.phoenix(v);
          final turn = chosen.length == 1 && at == 0
              ? legalTurn(deck, chosen, inHand)
              : getTurn(chosen);
          if (turn == null || turn.isInvalid || !beats(turn, deck.turn)) {
            continue;
          }
          if (at >= 0 && chosen.length > 1 && phoenixValueIn(turn.cards) != v) {
            continue;
          }
          if (turn.type == TurnType.fullHouse &&
              v == turn.value &&
              at >= 0 &&
              turn.cards.last.value > v) {
            continue;
          }
          if (at >= 0 &&
              turn.cards.length > 3 &&
              inHand.count(CardFace.values[v.toInt()]) >=
                  turn.cards.where((c) => c.value == v).length) {
            continue;
          }
          if (turn.type == TurnType.bomb && turn.cards.length > 4) {
            bool goesOn(int step, Card end) =>
                end.face.index + step >= 2 &&
                end.face.index + step <= 14 &&
                inHand.contains(cardOf(end.face.index + step, end.color.index));
            if (goesOn(1, turn.cards.first) || goesOn(-1, turn.cards.last)) {
              continue;
            }
          }
          shapes.add(_shape(turn));
        }
      }
      return shapes;
    }

    for (final (name, narrow) in [('any cards', false), ('few ranks', true)]) {
      test(name, () {
        final random = Random(7);
        for (var n = 0; n < 150; n++) {
          final low = 2 + random.nextInt(8);
          final pool = [
            for (final card in fullDeck)
              if (!narrow ||
                  !card.face.isRank ||
                  card.face.index >= low && card.face.index < low + 5)
                card,
          ]..shuffle(random);
          final held = pool.take(narrow ? 9 : 10).toList();
          final other = Hand(pool.skip(10).take(10));
          final leads = generateLegalTurns(DeckState.empty(), other);
          for (final deck in [
            DeckState.empty(),
            DeckState(leads[random.nextInt(leads.length)], CardFace.none),
          ]) {
            final shapes = [
              for (final turn in generateLegalTurns(deck, Hand(held)))
                _shape(turn),
            ];
            expect(shapes.toSet(), hasLength(shapes.length));
            expect(shapes.toSet(), subsets(held, deck));
            expect(shapes.toSet(), {
              for (final turn in generateLegalTurns(
                deck,
                Hand(held),
                everySuit: true,
              ))
                _shape(turn),
            });
          }
        }
      });
    }
  });

  test('every turn is what getTurn reads in its cards', () {
    final random = Random(3);
    for (var n = 0; n < 500; n++) {
      final held = Hand(([...fullDeck]..shuffle(random)).take(14));
      for (final turn in generateLegalTurns(DeckState.empty(), held)) {
        final read = getTurn(turn.cards);
        expect(_shape(read), _shape(turn));
        expect(read.cards, turn.cards);
        expect(held.minus(turn.cards), hasLength(14 - turn.cards.length));
      }
    }
  });

  group('suits', () {
    List<String> colors(String held, String shape, {bool everySuit = false}) {
      final turns = generateLegalTurns(
        DeckState.empty(),
        hand(held),
        everySuit: everySuit,
      );
      return [
        for (final turn in turns)
          if (ranks(turn.cards) == shape)
            turn.cards.map((c) => 'bgru '[c.color.index]).join(),
      ];
    }

    test('a person is offered every choice', () {
      expect(colors('Ar Au Ag', 'A A'), hasLength(1));
      expect(
        colors('Ar Au Ag', 'A A', everySuit: true),
        unorderedEquals(['ur', 'ug', 'rg']),
      );
    });

    test('a single, pair or triplet keeps the straight-flush bomb', () {
      const held = '3b 4b 5b 6b 7b 5r 5u Ph';
      expect(colors(held, '5'), isNot(contains('b')));
      expect(colors(held, '5 5'), ['ur']);
      expect(colors(held, 'Ph5 5'), isNot(contains(' b')));
      expect(colors(held, 'Ph5 5 5'), [' ur']);
      expect(colors(held, '5 5 5'), ['urb']);
    });

    test('with every eight in a straight flush, the one that keeps a bomb', () {
      // The red eight ends the only red bomb, the black one leaves 3 to 7.
      expect(colors('4r 5r 6r 7r 8r 3b 4b 5b 6b 7b 8b', '8'), ['b']);
    });
  });
}
