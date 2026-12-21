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

/// Whether [fullHouse] is two pairs and a Phoenix read as the lower triple
/// (5 5 5 K K from K K 5 5 + Phoenix): the same cards also make the higher
/// one, which beats everything the lower one beats.
bool isLowerPhoenixReading(TichuTurn fullHouse) {
  final phoenix = phoenixValueIn(fullHouse);
  if (phoenix == null) return false;
  final others = [
    for (final card in fullHouse.cards)
      if (card.face != CardFace.phoenix) card.value,
  ];
  // Two pairs: two distinct values, each twice.
  final distinct = others.toSet();
  if (distinct.length != 2 || others.where((v) => v == phoenix).length != 2) {
    return false;
  }
  return distinct.any((v) => v > phoenix);
}
