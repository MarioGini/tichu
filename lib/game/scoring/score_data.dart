import 'package:tichu/game/turn/tichu_data.dart';

/// Point values per card face. Only non-zero entries listed.
const Map<CardFace, int> cardPoints = {
  CardFace.five: 5,
  CardFace.ten: 10,
  CardFace.king: 10,
  CardFace.dragon: 25,
  CardFace.phoenix: -25,
};

int pointsForCard(Card card) => _facePoints(card.face);

int pointsForCards(Iterable<Card> cards) {
  var total = 0;
  if (cards is List<Card>) {
    // Indexed: a for-in over a list of unknown class goes through an
    // iterator object.
    for (var i = 0; i < cards.length; i++) {
      total += _facePoints(cards[i].face);
    }
    return total;
  }
  for (final c in cards) {
    total += _facePoints(c.face);
  }
  return total;
}

/// [cardPoints] as a switch (a map lookup per card is a hot spot of the
/// simulations).
int _facePoints(CardFace face) => switch (face) {
  CardFace.five => 5,
  CardFace.ten || CardFace.king => 10,
  CardFace.dragon => 25,
  CardFace.phoenix => -25,
  _ => 0,
};
