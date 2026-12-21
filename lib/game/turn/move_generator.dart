import 'package:tichu/game/turn/hand_masks.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// The legal plays of [hand] on [deck]'s trick, passing aside.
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
List<TichuTurn> generateLegalTurns(DeckState deck, List<Card> hand) {
  final turns = <TichuTurn>[];
  final h = _hand..load(hand);
  final table = deck.turn;
  switch (table.type) {
    case TurnType.none || TurnType.empty || TurnType.dog:
      h
        ..singles(turns, hand, null)
        ..pairs(turns, _anything)
        ..triplets(turns, _anything)
        ..straights(turns, 5, hand.length, _anything)
        ..pairStraights(turns, 4, hand.length, _anything)
        ..fullHouses(turns, _anything)
        ..bombs(turns, _anything);
      return turns;
    case TurnType.single:
      h.singles(turns, hand, table);
    case TurnType.pair:
      h.pairs(turns, table.value);
    case TurnType.triplet:
      h.triplets(turns, table.value);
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
