import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// The cards of [text], separated by spaces: a rank (2 to 10, J, Q, K, A) and
/// a colour (b black, g green, r red, u blue), `1` the Mah Jong, `Dog`, `Dr`,
/// and `Ph`, the Phoenix, or `Ph7.5` with a value.
List<Card> cards(String text) => [
  for (final word in text.split(' '))
    if (word.isNotEmpty) card(word),
];

Hand hand(String text) => Hand(cards(text));

Card card(String word) => switch (word) {
  '1' => Card(CardFace.mahJong, CardColor.special),
  'Dog' => Card(CardFace.dog, CardColor.special),
  'Dr' => Card(CardFace.dragon, CardColor.special),
  'Ph' => Card(CardFace.phoenix, CardColor.special),
  _ when word.startsWith('Ph') => Card.phoenix(double.parse(word.substring(2))),
  _ => Card(
    CardFace.ranks.singleWhere(
      (face) => rankLabel(face) == word.substring(0, word.length - 1),
    ),
    CardColor.values['bgru'.indexOf(word[word.length - 1])],
  ),
};

/// [cards] in the notation of [cards] without colours: `K K Ph5 5`.
String ranks(Iterable<Card> cards) => cards
    .map(
      (card) => switch (card.face) {
        CardFace.mahJong => '1',
        CardFace.dog => 'Dog',
        CardFace.dragon => 'Dr',
        CardFace.phoenix => 'Ph${card.value}'.replaceFirst('.0', ''),
        _ => rankLabel(card.face),
      },
    )
    .join(' ');
