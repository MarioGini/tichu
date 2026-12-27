import 'package:tichu/game/turn/hand_masks.dart';
import 'package:tichu/game/turn/rules.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// The legal plays of [hand] on [deck]'s trick, passing aside: those that
/// beat it, only those with the wished rank when the wish binds the hand
/// ([mustPlayWish]).
List<TichuTurn> generateLegalTurns(
  DeckState deck,
  List<Card> hand, {
  bool everySuit = false,
}) {
  final turns = _generate(deck, hand, everySuit: everySuit);
  if (mustPlayWish(deck, hand)) {
    turns.removeWhere((turn) => !holdsFace(turn.cards, deck.wish));
  }
  return turns;
}

/// The plays of [hand] that beat [deck]'s trick, the wish aside: every play
/// once by what it is (type, ranks, Phoenix or not), whatever its suits. Of
/// the same-rank cards a single, pair or triplet takes those outside a
/// straight-flush bomb first, so the hand keeps every bomb another choice
/// would keep; only the suits a straight flush needs tell plays of the same
/// ranks apart. With [everySuit] each choice of suits is a play of its own
/// (a person picks the actual cards, see
/// `GamePlayController.selectionAfterTap`).
///
/// Works on bit masks of the hand's ranks (bit v for the rank of value v,
/// the Mah Jong 1 up to the ace 14) and builds a [TichuTurn] only for the
/// plays it returns. The plays and their order, which bots and training
/// rows depend on: singles, pairs, triplets, straights, pair straights,
/// full houses, bombs on a lead; on a trick the plays of its type that beat
/// it, then every bomb (only the higher bombs on a bomb).
///
/// [hand] holds distinct cards of the deck (as dealt, the Phoenix
/// unvalued); it is not changed.
List<TichuTurn> _generate(
  DeckState deck,
  List<Card> hand, {
  required bool everySuit,
}) {
  final turns = <TichuTurn>[];
  final h = _hand..load(hand);
  final table = deck.turn;
  switch (table.type) {
    case TurnType.none || TurnType.empty || TurnType.dog:
      h
        ..singles(turns, null, everySuit: everySuit)
        ..pairs(turns, _anything, everySuit: everySuit)
        ..triplets(turns, _anything, everySuit: everySuit)
        ..straights(turns, 5, hand.length, _anything)
        ..pairStraights(turns, 4, hand.length, _anything)
        ..fullHouses(turns, _anything)
        ..bombs(turns, _anything);
      return turns;
    case TurnType.single:
      h.singles(turns, table, everySuit: everySuit);
    case TurnType.pair:
      h.pairs(turns, table.value, everySuit: everySuit);
    case TurnType.triplet:
      h.triplets(turns, table.value, everySuit: everySuit);
    case TurnType.straight:
      final length = table.cards.length;
      h.straights(turns, length, length, table.value);
    case TurnType.pairStraight:
      final length = table.cards.length;
      if (length.isEven) h.pairStraights(turns, length, length, table.value);
    case TurnType.fullHouse:
      h.fullHouses(turns, table.value);
    case TurnType.bomb:
      h.bombs(turns, table.value);
      return turns;
  }
  // A bomb goes on any trick but a higher bomb.
  h.bombs(turns, _anything);
  return turns;
}

const double _anything = HandMasks.anything;

/// One per isolate: [generateLegalTurns] loads it for each call (it does
/// not call itself, and an isolate runs one call at a time).
final HandMasks _hand = HandMasks();
