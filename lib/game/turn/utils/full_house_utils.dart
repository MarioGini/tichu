import 'package:tichu/game/turn/hand_masks.dart';
import 'package:tichu/game/turn/tichu_data.dart';

final HandMasks _hand = HandMasks();

/// The full houses in [input] (distinct cards of the deck, the Phoenix
/// unvalued), both readings of two pairs and the Phoenix: triples (their
/// three highest-coloured cards) with the two highest-coloured cards of
/// another triple or a pair, then a pair and the Phoenix with another pair
/// or a triple, then a triple with a single and the Phoenix.
List<TichuTurn> getFullHouses(List<Card> input) {
  final fullHouses = <TichuTurn>[];
  (_hand..load(input)).fullHouses(
    fullHouses,
    HandMasks.anything,
    higherReadingsOnly: false,
  );
  return fullHouses;
}

/// The Phoenix's value in a full house, or null when it holds no Phoenix.
double? phoenixValueIn(TichuTurn turn) {
  for (final card in turn.cards) {
    if (card.face == CardFace.phoenix) return card.value;
  }
  return null;
}
