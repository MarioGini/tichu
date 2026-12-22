import 'package:tichu/game/turn/hand_masks.dart';
import 'package:tichu/game/turn/tichu_data.dart';

final HandMasks _hand = HandMasks();

/// The pair straights of [desiredLength] cards in [input] (distinct cards
/// of the deck, the Phoenix unvalued), one per top rank: each pair the two
/// lowest-coloured cards of its rank, the Phoenix and a single card making
/// one pair.
List<TichuTurn> getPairStraights(List<Card> input, int desiredLength) {
  final pairStraights = <TichuTurn>[];
  if (desiredLength.isOdd) return pairStraights;
  (_hand..load(input)).pairStraights(
    pairStraights,
    desiredLength,
    desiredLength,
    HandMasks.anything,
  );
  return pairStraights;
}

/// Whether [input] are at least two pairs of consecutive values (a valued
/// Phoenix counts as its value), without the Mah Jong, Dragon and Dog.
bool isPairStraight(List<Card> input) {
  final length = input.length;
  if (length < 4 || length.isOdd) return false;
  var low = double.infinity;
  for (final card in input) {
    if (card.face == CardFace.mahJong ||
        card.face == CardFace.dragon ||
        card.face == CardFace.dog) {
      return false;
    }
    if (card.value < low) low = card.value;
  }
  // Each value twice, at an offset 0..length/2-1 from the lowest.
  var once = 0;
  var twice = 0;
  for (final card in input) {
    final offset = card.value - low;
    if (offset != offset.roundToDouble() || offset >= length ~/ 2) {
      return false;
    }
    final bit = 1 << offset.toInt();
    if (twice & bit != 0) return false;
    twice |= once & bit;
    once |= bit;
  }
  return true;
}
