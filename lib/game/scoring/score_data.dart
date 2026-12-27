import 'package:tichu/game/turn/tichu_data.dart';

/// The points of a card in the tricks.
int pointsOf(Card card) => switch (card.face) {
  CardFace.five => 5,
  CardFace.ten || CardFace.king => 10,
  CardFace.dragon => 25,
  CardFace.phoenix => -25,
  _ => 0,
};

int pointsForCards(Iterable<Card> cards) {
  var total = 0;
  for (final card in cards) {
    total += pointsOf(card);
  }
  return total;
}
