import 'package:meta/meta.dart';
import 'package:tichu/game/turn/hand.dart';

enum CardFace {
  none,
  mahJong,
  two,
  three,
  four,
  five,
  six,
  seven,
  eight,
  nine,
  ten,
  jack,
  queen,
  king,
  ace,
  dragon,
  phoenix,
  dog;

  /// The thirteen ranks, two to ace.
  static final List<CardFace> ranks = values.sublist(two.index, dragon.index);

  /// One of [ranks].
  bool get isRank => index >= two.index && index <= ace.index;
}

/// Label of a rank face ([CardFace.isRank]): `2`..`10`, `J`, `Q`, `K`, `A`.
String rankLabel(CardFace face) => switch (face) {
  CardFace.jack => 'J',
  CardFace.queen => 'Q',
  CardFace.king => 'K',
  CardFace.ace => 'A',
  _ => '${Card.getValue(face).toInt()}',
};

// Special is the "color" for the four special cards of the deck.
enum CardColor { black, green, red, blue, special }

@immutable
class Card {
  final CardFace face;
  final CardColor color;
  final double value;

  Card(this.face, this.color) : value = getValue(face);

  // Play phoenix with a specific value.
  const Card.phoenix(this.value)
    : face = CardFace.phoenix,
      color = CardColor.special;

  static double getValue(CardFace face) => switch (face) {
    CardFace.dragon => 25,
    CardFace.phoenix => -10,
    CardFace.dog => -2,
    _ => face.index.toDouble(),
  };

  @override
  bool operator ==(Object other) =>
      other is Card &&
      color == other.color &&
      face == other.face &&
      value == other.value;

  @override
  int get hashCode => face.index + 5 * color.index + value.toInt() * 17;
}

/// From high to low by value, then by colour.
int compareCards(Card a, Card b) {
  final byValue = b.value.compareTo(a.value);
  return byValue != 0 ? byValue : b.color.index - a.color.index;
}

/// The order of a hand on the screen: the Dragon, the Phoenix, the ranks
/// from high to low, the Mah Jong and the Dog.
int compareCardsForDisplay(Card a, Card b) {
  int place(Card card) => switch (card.face) {
    CardFace.dog => 0,
    CardFace.dragon => CardFace.values.length,
    final face => face.index,
  };
  final byPlace = place(b) - place(a);
  return byPlace != 0 ? byPlace : b.color.index - a.color.index;
}

enum TurnType {
  none,
  empty,
  single,
  pair,
  pairStraight, // Length of straight to be determined from number of cards.
  triplet,
  fullHouse,
  straight, // Length of straight to be determined from number of cards.
  dog,
  bomb, // Either four of a kind or a straight bomb
}

/// A play: what the cards of [hand] make.
@immutable
class TichuTurn {
  /// The play of [value] that [hand] makes as [type], its Phoenix, if any,
  /// standing for [phoenix].
  TichuTurn.of(this.type, this.hand, this.value, [this.phoenix = 0]);

  /// No turn: a pass, or cards that make no play.
  static final TichuTurn invalid = TichuTurn.of(TurnType.none, Hand.empty, 0);

  /// The top of a trick without plays.
  static final TichuTurn empty = TichuTurn.of(TurnType.empty, Hand.empty, 1);

  final TurnType type;
  final Hand hand;

  /// The highest value of its cards; a full house has its triplet's, a bomb
  /// its [bombValue].
  final double value;

  /// The value of its Phoenix, 0 without one.
  final double phoenix;

  int get length => hand.length;
  bool get isInvalid => type == TurnType.none;

  /// The cards from high to low ([compareCards]), a full house's triplet
  /// first, the Phoenix with its value. Listed when first asked for: most
  /// plays only get compared.
  late final List<Card> cards = List.unmodifiable(
    <Card>[
      for (final card in hand.cards)
        if (card.face == CardFace.phoenix) Card.phoenix(phoenix) else card,
    ]..sort((a, b) {
      final triplet = type == TurnType.fullHouse && a.value != b.value;
      return triplet ? (a.value == value ? -1 : 1) : compareCards(a, b);
    }),
  );

  /// A bomb's value: four of a kind its rank, a straight flush 20 per card
  /// beyond four plus its top card, so a longer one beats a shorter one and
  /// every straight flush beats four of a kind.
  static double bombValue(int length, double top) =>
      length == 4 ? top : 20.0 * (length - 4) + top;

  @override
  bool operator ==(Object other) =>
      other is TichuTurn &&
      type == other.type &&
      phoenix == other.phoenix &&
      hand == other.hand;

  @override
  int get hashCode => Object.hash(type, phoenix, hand);
}

/// The top play of the trick and the wish in force.
@immutable
class DeckState {
  final TichuTurn turn;
  final CardFace wish;

  const DeckState(this.turn, this.wish);

  /// No play yet: the next player leads.
  DeckState.empty([this.wish = CardFace.none]) : turn = TichuTurn.empty;

  /// Whether the next player leads: anything may be played, but not passed.
  bool get isLead => turn.hand.isEmpty;
}
