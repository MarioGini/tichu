import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/bot_plays.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/full_deck.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/legal_plays.dart';
import 'package:tichu/game/turn/rules.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import '../../utils/cards.dart';

/// All the plays of the subsets of [held] that beat [deck]'s trick, the
/// Phoenix with every rank.
Set<TichuTurn> _subsets(List<Card> held, DeckState deck) {
  final free = DeckState(deck.turn, CardFace.none);
  final plays = <TichuTurn>{};
  for (var set = 1; set < 1 << held.length; set++) {
    final chosen = [
      for (var i = 0; i < held.length; i++)
        if (set & (1 << i) != 0) held[i],
    ];
    final at = chosen.indexWhere((c) => c.face == CardFace.phoenix);
    for (var v = 2.0; v <= (at < 0 || chosen.length == 1 ? 2 : 14); v++) {
      if (at >= 0) chosen[at] = Card.phoenix(v);
      final turn = legalTurn(free, getTurn(chosen), Hand(held));
      if (turn != null) plays.add(turn);
    }
  }
  return plays;
}

void main() {
  for (final (name, ranksHeld) in [('any cards', 13), ('few ranks', 5)]) {
    test('every play, each once, and the wish: $name', () {
      final random = Random(11);
      var bound = 0;
      for (var n = 0; n < 120; n++) {
        final low = 2 + random.nextInt(14 - ranksHeld);
        final pool = [
          for (final card in fullDeck)
            if (!card.face.isRank ||
                card.face.index >= low && card.face.index < low + ranksHeld)
              card,
        ]..shuffle(random);
        final held = pool.take(9).toList();
        final hand = Hand(held);
        final leads = legalPlays(
          DeckState.empty(),
          Hand(pool.skip(9).take(9)),
        ).toList();
        for (final top in [
          TichuTurn.empty,
          leads[random.nextInt(leads.length)],
        ]) {
          final all = _subsets(held, DeckState(top, CardFace.none));
          final plays = legalPlays(DeckState(top, CardFace.none), hand);
          expect(plays, hasLength(all.length));
          expect(plays.toSet(), all);

          for (final wish in CardFace.ranks) {
            final deck = DeckState(top, wish);
            final wished = all.where((play) => play.hand.holds(wish)).toSet();
            expect(mustPlayWish(deck, hand), wished.isNotEmpty);
            expect(
              legalPlays(deck, hand).toSet(),
              wished.isEmpty ? all : wished,
            );
            expect(
              legalPlays(deck, hand).toSet(),
              containsAll(botPlays(deck, hand)),
            );
            if (wished.isNotEmpty) bound++;
          }
        }
      }
      expect(bound, greaterThan(100));
    });
  }

  test('what the shortlist of the bots leaves out is offered', () {
    Iterable<String> plays(String held) => legalPlays(
      DeckState.empty(),
      hand(held),
    ).map((turn) => ranks(turn.cards));
    expect(
      plays('5r 5u Kg Kb Ph'),
      containsAll(['Ph5 5 5 K K', 'Ph13 K K 5 5']),
    );
    expect(plays('5r 6u 7g 8b 9r Ph'), contains('9 8 Ph7 6 5'));
    expect(plays('4r 5r 6r 7r 8r 9r'), contains('8 7 6 5 4'));
    expect(plays('Ar Au Ag').where((play) => play == 'A A'), hasLength(3));
  });
}
