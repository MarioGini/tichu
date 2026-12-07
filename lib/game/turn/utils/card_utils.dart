import 'package:meta/meta.dart';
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

/// [cards] grouped by face, the groups in the order of each face's first
/// card and each group in the order of [cards]: the entries of
/// [getOccurrenceCount] with their cards, without a map.
List<List<Card>> groupByFace(List<Card> cards) {
  final byFace = List<List<Card>?>.filled(CardFace.values.length, null);
  final groups = <List<Card>>[];
  for (final card in cards) {
    final group = byFace[card.face.index];
    if (group == null) {
      final created = [card];
      byFace[card.face.index] = created;
      groups.add(created);
    } else {
      group.add(card);
    }
  }
  return groups;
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

@immutable
class ConnectedCards {
  final int beginIdx;
  final int endIdx;

  const ConnectedCards(this.beginIdx, this.endIdx);

  // Override to allow testing
  @override
  bool operator ==(Object other) =>
      other is ConnectedCards &&
      beginIdx == other.beginIdx &&
      endIdx == other.endIdx;

  @override
  int get hashCode => beginIdx + 5 * endIdx;
}

List<ConnectedCards> findConnectedCards(List<Card> input) {
  final cards = List<Card>.of(input)..sort(compareCards);
  final connected = <ConnectedCards>[];
  var beginIdx = 0;
  var endIdx = 0;

  for (var i = 1; i < cards.length; ++i) {
    if (cards[i].value + 1 != cards[i - 1].value) {
      connected.add(ConnectedCards(beginIdx, endIdx));
      beginIdx = i;
    }
    endIdx = i;
  }
  if (endIdx == cards.length - 1) {
    connected.add(ConnectedCards(beginIdx, endIdx));
  }

  return connected;
}
