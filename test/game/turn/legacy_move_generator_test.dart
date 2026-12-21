import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/turn/move_generator.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import 'legacy_move_generator.dart';

/// The bit mask move generator against the one it replaced: the same
/// plays, in the same order, with the same cards in the same order.
void main() {
  List<Card> fullDeck() => [
    for (final color in [
      CardColor.black,
      CardColor.green,
      CardColor.red,
      CardColor.blue,
    ])
      for (final face in CardFace.ranks) Card(face, color),
    for (final face in [
      CardFace.mahJong,
      CardFace.dragon,
      CardFace.phoenix,
      CardFace.dog,
    ])
      Card(face, CardColor.special),
  ];

  String describeCard(Card c) => '${c.face.name}/${c.color.name}/${c.value}';

  String describe(List<TichuTurn> turns) => [
    for (final turn in turns)
      '${turn.type.name} ${turn.value} ${turn.cards.map(describeCard).join(' ')}',
  ].join('\n');

  // Kinds of plays compared, to check that the hands below make them all.
  final covered = <String>{};

  void expectSame(DeckState deck, List<Card> hand) {
    final before = List<Card>.of(hand);
    final expected = legacyGenerateLegalTurns(deck, hand);
    for (final turn in expected) {
      final phoenix = turn.cards.any((c) => c.face == CardFace.phoenix);
      covered.add(
        '${turn.type.name}${phoenix ? '+phoenix' : ''}'
        '${turn.type == TurnType.bomb && turn.cards.length > 4 ? ' straight' : ''}',
      );
    }
    final actual = generateLegalTurns(deck, hand);
    expect(hand, before, reason: 'the hand is not changed');
    expect(
      describe(actual),
      describe(expected),
      reason:
          'table ${deck.turn.type.name} ${describe([deck.turn])}, hand '
          '${[for (final c in hand) '${c.face.name}/${c.color.name}'].join(' ')}',
    );
  }

  /// Hands that make many combinations: few ranks, many cards of each.
  List<Card> denseHand(Random rng, List<Card> deck) {
    final ranks = [...CardFace.ranks]..shuffle(rng);
    final chosen = ranks.take(3 + rng.nextInt(6)).toSet();
    final pool = [
      for (final card in deck)
        if (chosen.contains(card.face) || !card.face.isRank) card,
    ]..shuffle(rng);
    return pool.take(5 + rng.nextInt(10)).toList();
  }

  /// Hands with runs: consecutive ranks, mostly in one or two colours
  /// (straights, straight bombs, pair straights).
  List<Card> runHand(Random rng, List<Card> deck) {
    final low = 1 + rng.nextInt(9);
    final top = min(14, low + 4 + rng.nextInt(6));
    final colors = {
      CardColor.values[rng.nextInt(4)],
      CardColor.values[rng.nextInt(4)],
    };
    final pool = [
      for (final card in deck)
        if (card.value >= low &&
            card.value <= top &&
            (colors.contains(card.color) || rng.nextInt(4) == 0))
          card
        else if (!card.face.isRank && rng.nextBool())
          card,
    ]..shuffle(rng);
    return pool.take(14).toList();
  }

  List<Card> randomHand(Random rng, List<Card> deck, int round) =>
      switch (round % 3) {
        0 => (List<Card>.of(
          deck,
        )..shuffle(rng)).take(1 + rng.nextInt(14)).toList(),
        1 => denseHand(rng, deck),
        _ => runHand(rng, deck),
      };

  test('the same plays as the legacy generator, on every kind of trick', () {
    final rng = Random(7);
    final deck = fullDeck();
    for (var round = 0; round < 6000; round++) {
      final hand = randomHand(rng, deck, round);
      expectSame(DeckState.invalid(), hand);
      expectSame(
        DeckState(TichuTurn(TurnType.empty, const []), CardFace.none),
        hand,
      );
      expectSame(
        DeckState(
          TichuTurn(TurnType.dog, [Card(CardFace.dog, CardColor.special)]),
          CardFace.none,
        ),
        hand,
      );
      // Tables from the leads of other hands: every kind of play.
      final other = (List<Card>.of(deck)..shuffle(rng)).take(14).toList();
      final leads = legacyGenerateLegalTurns(DeckState.invalid(), other)
        ..shuffle(rng);
      for (final lead in leads.take(12)) {
        expectSame(DeckState(lead, CardFace.none), hand);
      }
      final denseLeads = legacyGenerateLegalTurns(
        DeckState.invalid(),
        randomHand(rng, deck, round + 1),
      )..shuffle(rng);
      for (final lead in denseLeads.take(12)) {
        expectSame(DeckState(lead, CardFace.none), hand);
      }
    }
    expect(covered, {
      'single',
      'single+phoenix',
      'pair',
      'pair+phoenix',
      'triplet',
      'triplet+phoenix',
      'straight',
      'straight+phoenix',
      'pairStraight',
      'pairStraight+phoenix',
      'fullHouse',
      'fullHouse+phoenix',
      'bomb',
      'bomb straight',
    });
  });

  test('the same plays on a Phoenix single and on the Dragon', () {
    final rng = Random(11);
    final deck = fullDeck();
    final tables = [
      TichuTurn(TurnType.single, const [Card.phoenix(1.5)]),
      TichuTurn(TurnType.single, const [Card.phoenix(9.5)]),
      TichuTurn(TurnType.single, [Card(CardFace.dragon, CardColor.special)]),
      TichuTurn(TurnType.single, [Card(CardFace.mahJong, CardColor.special)]),
    ];
    for (var round = 0; round < 500; round++) {
      final hand = (List<Card>.of(
        deck,
      )..shuffle(rng)).take(1 + rng.nextInt(14)).toList();
      for (final table in tables) {
        expectSame(DeckState(table, CardFace.none), hand);
      }
    }
  });
}
