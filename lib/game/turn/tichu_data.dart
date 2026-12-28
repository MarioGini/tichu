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
  static const List<CardFace> ranks = [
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
  ];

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

// Cards are sorted based on their value. This sorts in descending order.
int compareCards(Card a, Card b) {
  final valueComparison = b.value.compareTo(a.value);
  if (valueComparison != 0) {
    return valueComparison;
  }

  final colorComparison = b.color.index.compareTo(a.color.index);
  if (colorComparison != 0) {
    return colorComparison;
  }

  return b.face.index.compareTo(a.face.index);
}

/// Display rank for hand ordering — specials get fixed positions so the
/// player sees them in a consistent, intuitive spot (dragon/phoenix high,
/// mahjong low, dog lowest).
int displayRank(Card card) => switch (card.face) {
  CardFace.dragon => 1000,
  CardFace.phoenix => 900,
  CardFace.mahJong => 0,
  CardFace.dog => -100,
  _ => 100 + Card.getValue(card.face).toInt(),
};

/// Sort comparator for hand display (descending by display rank, then color,
/// then face). Use with [List.sort].
int compareCardsForDisplay(Card a, Card b) {
  final rankCmp = displayRank(b).compareTo(displayRank(a));
  if (rankCmp != 0) return rankCmp;
  final colorCmp = b.color.index.compareTo(a.color.index);
  if (colorCmp != 0) return colorCmp;
  return b.face.index.compareTo(a.face.index);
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
  /// [cards] as a play of [type], which they must make.
  factory TichuTurn(TurnType type, List<Card> cards) {
    final values = [for (final card in cards) card.value]..sort();
    return TichuTurn.of(type, Hand(cards), switch (type) {
      TurnType.none => 0,
      TurnType.empty || TurnType.dog => 1,
      TurnType.bomb => bombValue(cards.length, values.last),
      // The third of five in order is one of the triplet.
      TurnType.fullHouse => values[2],
      _ => values.last,
    }, phoenixValueIn(cards) ?? 0);
  }

  /// The play of [value] that [hand] makes as [type], its Phoenix, if any,
  /// standing for [phoenix].
  TichuTurn.of(this.type, this.hand, this.value, [this.phoenix = 0]);

  /// No turn: cards that make no play, or an empty trick.
  static final TichuTurn invalid = TichuTurn.of(TurnType.none, Hand.empty, 0);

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
  late final List<Card> cards = List.unmodifiable(_listed());

  Iterable<Card> _listed() {
    if (!hand.hasPhoenix && type != TurnType.fullHouse) {
      return hand.cards.reversed;
    }
    final all = [
      for (final card in hand.cards)
        if (card.face == CardFace.phoenix) Card.phoenix(phoenix) else card,
    ]..sort(compareCards);
    if (type != TurnType.fullHouse) return all;
    return [
      ...all.where((card) => card.value == value),
      ...all.where((card) => card.value != value),
    ];
  }

  /// A bomb's value: four of a kind its rank, a straight flush 20 per card
  /// beyond four plus its top card, so a longer one beats a shorter one and
  /// every straight flush beats four of a kind.
  static double bombValue(int length, double top) =>
      length == 4 ? top : 20.0 * (length - 4) + top;

  @override
  bool operator ==(Object other) =>
      other is TichuTurn &&
      type == other.type &&
      value == other.value &&
      phoenix == other.phoenix &&
      hand == other.hand;

  @override
  int get hashCode => Object.hash(type, value, hand);
}

/// The value of the Phoenix among [cards], or null.
double? phoenixValueIn(List<Card> cards) {
  for (final card in cards) {
    if (card.face == CardFace.phoenix) return card.value;
  }
  return null;
}

/// The top play of the trick and the wish in force.
@immutable
class DeckState {
  final TichuTurn turn;
  final CardFace wish;

  const DeckState(this.turn, this.wish);

  /// No play yet: the next player leads.
  DeckState.empty([this.wish = CardFace.none]) : turn = _emptyTurn;

  static final TichuTurn _emptyTurn = TichuTurn.of(
    TurnType.empty,
    Hand.empty,
    1,
  );

  /// Whether the next player leads: anything may be played, but not passed.
  bool get isLead => turn.type == TurnType.empty || turn.type == TurnType.none;
}
