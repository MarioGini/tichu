import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// The 56 cards of the game, in the order that seeded shuffles start from.
final List<Card> fullDeck = List.unmodifiable([
  for (final color in const [1, 3, 0, 2]) ...[
    cardOf(CardFace.ace.index, color),
    for (final face in CardFace.ranks.take(12)) cardOf(face.index, color),
  ],
  for (final face in const [
    CardFace.mahJong,
    CardFace.phoenix,
    CardFace.dog,
    CardFace.dragon,
  ])
    cardOf(face.index, 4),
]);
