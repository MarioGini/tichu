import 'package:tichu/game/turn/tichu_data.dart';

// Returns number of occurrences of the card face in the list.
int occurrences(CardFace face, List<Card> cards) {
  var occurrences = 0;
  for (final card in cards) {
    if (card.face == face) ++occurrences;
  }

  return occurrences;
}

// Returns map containing occurrence information of all cards.
Map<CardFace, int> getOccurrenceCount(List<Card> cards) {
  // Counted in a list, then one map entry per face in the order of its
  // first card (the map's key order).
  final counts = List<int>.filled(CardFace.values.length, 0);
  final order = <CardFace>[];
  for (var i = 0; i < cards.length; i++) {
    final face = cards[i].face;
    if (counts[face.index]++ == 0) order.add(face);
  }
  return {for (final face in order) face: counts[face.index]};
}

// Returns true when all cards in the list have the same color.
bool uniformColor(List<Card> cards) {
  var uniformColor = true;
  var i = 0;
  while (i <= cards.length - 2) {
    if (cards[i].color != cards[i + 1].color) {
      uniformColor = false;
      break;
    }
    ++i;
  }

  return uniformColor;
}
