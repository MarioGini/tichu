import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/claim_analysis.dart';
import 'package:tichu/game/turn/full_deck.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/move_generator.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import '../utils/cards.dart';
import 'ai_test_fixtures.dart';

const List<CardColor> _suits = [
  CardColor.black,
  CardColor.green,
  CardColor.red,
  CardColor.blue,
];

/// Every card but the Phoenix, the Dragon and the Dog.
final Hand _ranks = Hand.empty.rest.minus(cards('Ph Dr Dog'));

/// The score `64 * min beatable - max unbeatable` of a hand, from every lead
/// partition by brute force on the card level: the combination holding the
/// lowest remaining card (by rank, the Phoenix last) is one of the move
/// generator's leads of the remaining cards; [CardKnowledge]'s beatability,
/// the Dog counts as beatable. The memo is shared between calls.
int Function(Hand) referenceClaim(CardKnowledge k) {
  final memo = <Hand, int>{};
  final deck = DeckState(TichuTurn(TurnType.empty, const []), CardFace.none);
  int order(Card card) => switch (card.face) {
    CardFace.phoenix => 99,
    CardFace.dragon => 50,
    CardFace.dog => 0,
    _ => faceRank(card.face),
  };
  int solve(Hand rest) {
    if (rest.isEmpty) return 0;
    final hit = memo[rest];
    if (hit != null) return hit;
    var low = rest.first;
    for (final card in rest) {
      if (order(card) < order(low)) low = card;
    }
    var best = 1 << 20;
    for (final turn in [
      ...generateLegalTurns(deck, rest),
      ...straightFlushRuns(rest),
    ]) {
      if (!Hand(turn.cards).contains(low)) continue;
      final isDog =
          turn.cards.length == 1 && turn.cards.first.face == CardFace.dog;
      final beatable = isDog || k.canBeBeaten(turn);
      final v = (beatable ? 64 : -1) + solve(rest.minus(turn.cards));
      if (v < best) best = v;
    }
    return memo[rest] = best;
  }

  return solve;
}

/// Every run of >= 5 consecutive cards of one colour in [cards], as bombs
/// (the generator lists only the longest run per colour).
List<TichuTurn> straightFlushRuns(Hand cards) => [
  for (final color in _suits)
    for (var lo = 2; lo <= 10; lo++)
      for (var hi = lo + 4; hi <= 14; hi++)
        if ([
          for (var r = lo; r <= hi; r++)
            cards.any((x) => x.color == color && faceRank(x.face) == r),
        ].every((held) => held))
          TichuTurn(TurnType.bomb, [
            for (final x in cards)
              if (x.color == color &&
                  faceRank(x.face) >= lo &&
                  faceRank(x.face) <= hi)
                x,
          ]),
];

extension on ClaimSolver {
  /// The solver's score of a hand, decoded (exact below [ClaimResult.cap]).
  ({int minBeatable, int unbeatable}) claim(String cards) {
    final score = handOf(hand(cards)).score;
    final b = (score + 63) ~/ 64;
    return (minBeatable: b, unbeatable: 64 * b - score);
  }
}

List<double> features(int score) {
  final out = Float64List(3);
  ClaimResult.writeScore(score, out, 0);
  return out;
}

void main() {
  // (the hand, the unseen cards, `min beatable`, `unbeatable`)
  final all = _ranks.plus(cards('Ph Dr'));
  final noDragon = _ranks.plus(cards('Ph'));
  final noPhoenix = _ranks.plus(cards('Dr'));
  for (final (what, held, unseen, beatable, unbeatable) in [
    ('aces, nothing above', 'Ab Ar', hand('Kb Kg Ku 5b 5g'), 0, 2),
    ('the pair is safe from the Dragon', 'Ab Ar', hand('Kb Kg Dr'), 0, 1),
    ('kings, a pair of aces out', 'Kb Kr 5b', hand('Ab Ag 9b 9g 9r'), 2, 0),
    ('kings, one ace out', 'Kb Kr 5b', hand('Ab 9b 9g 9r'), 1, 1),
    ('kings, ace and Phoenix out', 'Kb Kr 5b', hand('Ab 9b 9g 9r Ph'), 2, 0),
    ('two low singles', '3b 7b Dr', all, 2, 1),
    ('ace and Phoenix, a pair', 'Ab Ph', noPhoenix, 0, 1),
    ('straight to the Phoenix ace', '10b Jr Qb Ku Ph 4b', noPhoenix, 1, 1),
    ('the Phoenix in a gap', '9b 10b Qb Kb Ar Ph', noPhoenix, 0, 1),
    ('the Phoenix in a pair straight', 'Qb Qr Kb Ph Ab Ar', noPhoenix, 0, 1),
    ('four of a kind', '7b 7g 7r 7u 3b', all, 1, 1),
    ('straight flush, two singles', '2r 3r 4r 5r 6r 6b 9b', all, 2, 1),
    ('Dog and Dragon', 'Dog Dr', noDragon, 1, 1),
    ('the Dog gives the lead away', 'Dog 3b', noDragon, 2, 0),
    ('nothing', '', noDragon, 0, 0),
    ('Mah Jong straight', '1 2b 3b 4b 5b', hand('7b'), 0, 1),
  ]) {
    test('ClaimSolver: $what', () {
      expect(ClaimSolver.against(unseen).claim(held), (
        minBeatable: beatable,
        unbeatable: unbeatable,
      ));
    });
  }

  test('matches a card-level brute force over generator leads', () {
    final rng = Random(11);
    final deck = [...fullDeck];
    var claimable = 0;
    var checked = 0;
    for (var trial = 0; trial < 1500; trial++) {
      deck.shuffle(rng);
      final n = 1 + rng.nextInt(14);
      final mine = deck.sublist(0, n);
      // A random part of the rest is unseen (spread over the others).
      final unseenCount = rng.nextInt(deck.length - n);
      final others = <int, List<Card>>{aiLeft: [], aiPartner: [], aiRight: []};
      final ids = others.keys.toList();
      for (var i = 0; i < unseenCount; i++) {
        others[ids[i % 3]]!.add(deck[n + i]);
      }
      final k = CardKnowledge.fromSnapshot(
        aiSnapshot(myHand: mine, otherHands: others),
        aiSelf,
      );
      final solver = ClaimSolver.of(k);
      final reference = referenceClaim(k);
      final mineHand = Hand(mine);
      final score = reference(mineHand);
      expect(
        features(solver.handOf(mineHand).score),
        features(score),
        reason: 'hand ${mine.map((x) => x.face.name).join(' ')}',
      );
      // Sub-hands after each lead, from the memo or searched, match the
      // brute force too.
      final hand = solver.handOf(mineHand);
      final turns =
          trial % 4 ==
              0 // the brute force is slow
          ? generateLegalTurns(DeckState.empty(), mineHand)
          : const <TichuTurn>[];
      for (final turn in turns) {
        final remaining = mineHand.minus(turn.cards);
        expect(
          features(solver.after(hand, turn.cards, remaining)),
          features(reference(remaining)),
          reason: 'after ${turn.cards.map((x) => x.face.name)}',
        );
      }
      checked++;
      if (score <= 64) claimable++;
    }
    expect(checked, 1500);
    expect(claimable, greaterThan(100)); // the test covers both outcomes
  });
}
