import 'package:tichu/game/turn/tichu_data.dart';

/// The 56 cards of the game.
final List<Card> fullDeck = List.unmodifiable([
  for (final color in const [
    CardColor.green,
    CardColor.blue,
    CardColor.black,
    CardColor.red,
  ]) ...[
    Card(CardFace.ace, color),
    for (final face in CardFace.ranks)
      if (face != CardFace.ace) Card(face, color),
  ],
  Card(CardFace.mahJong, CardColor.special),
  Card(CardFace.phoenix, CardColor.special),
  Card(CardFace.dog, CardColor.special),
  Card(CardFace.dragon, CardColor.special),
]);
