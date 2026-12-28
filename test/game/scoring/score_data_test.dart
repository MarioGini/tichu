import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/scoring/score_data.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';

const Set<CardFace> _specials = {
  CardFace.mahJong,
  CardFace.dragon,
  CardFace.phoenix,
  CardFace.dog,
};

int _points(Card card) => pointsForCards(Hand([card]));

void main() {
  test('card points: 5s, 10s and kings, the Dragon and the Phoenix', () {
    const expected = {
      CardFace.five: 5,
      CardFace.ten: 10,
      CardFace.king: 10,
      CardFace.dragon: 25,
      CardFace.phoenix: -25,
    };
    for (final face in CardFace.values.where((f) => f != CardFace.none)) {
      final card = Card(
        face,
        _specials.contains(face) ? CardColor.special : CardColor.red,
      );
      expect(_points(card), expected[face] ?? 0, reason: '$face');
    }
  });

  test('a full deck is worth 100 and pointsForCards sums the cards', () {
    final deck = [
      for (final face in CardFace.values)
        if (_specials.contains(face))
          Card(face, CardColor.special)
        else if (face != CardFace.none)
          for (final color in CardColor.values)
            if (color != CardColor.special) Card(face, color),
    ];
    expect(deck, hasLength(56));
    expect(pointsForCards(Hand(deck)), 100);
    expect(pointsForCards(Hand.empty), 0);
  });
}
