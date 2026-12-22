import 'package:tichu/game/turn/hand_masks.dart';
import 'package:tichu/game/turn/tichu_data.dart';

final HandMasks _hand = HandMasks();

/// The straights of [desiredLength] cards in [input] (distinct cards of
/// the deck, the Phoenix unvalued), one per list of ranks: each rank its
/// highest-coloured card, the Phoenix filling one rank. A straight in one
/// suit stays a straight here (the move generator lists it as a bomb).
List<TichuTurn> getStraights(List<Card> input, int desiredLength) {
  final straights = <TichuTurn>[];
  (_hand..load(input)).straights(
    straights,
    desiredLength,
    desiredLength,
    HandMasks.anything,
    breakSuits: false,
  );
  return straights;
}

/// Whether [input] are at least five cards of consecutive values (a
/// valued Phoenix counts as its value), without the Dragon and the Dog.
bool isStraight(List<Card> input) {
  if (input.length < 5) return false;
  var low = double.infinity;
  for (final card in input) {
    if (card.face == CardFace.dragon || card.face == CardFace.dog) {
      return false;
    }
    if (card.value < low) low = card.value;
  }
  // Each value once, at an offset 0..length-1 from the lowest.
  var offsets = 0;
  for (final card in input) {
    final offset = card.value - low;
    if (offset != offset.roundToDouble() || offset >= input.length) {
      return false;
    }
    final bit = 1 << offset.toInt();
    if (offsets & bit != 0) return false;
    offsets |= bit;
  }
  return true;
}
