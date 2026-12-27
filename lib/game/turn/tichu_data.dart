import 'package:meta/meta.dart';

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

  static double getValue(CardFace cardFace) => switch (cardFace) {
    CardFace.mahJong => 1.0,
    CardFace.two => 2.0,
    CardFace.three => 3.0,
    CardFace.four => 4.0,
    CardFace.five => 5.0,
    CardFace.six => 6.0,
    CardFace.seven => 7.0,
    CardFace.eight => 8.0,
    CardFace.nine => 9.0,
    CardFace.ten => 10.0,
    CardFace.jack => 11.0,
    CardFace.queen => 12.0,
    CardFace.king => 13.0,
    CardFace.ace => 14.0,
    CardFace.dragon => 25.0,
    CardFace.phoenix => -10.0,
    CardFace.dog => -2.0,
    CardFace.none => 0.0,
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

/// [cards] in the order of [compareCards]: the list itself when it already
/// is, as nearly every generated turn's, else a sorted copy.
List<Card> inOrder(List<Card> cards) {
  for (var i = 1; i < cards.length; i++) {
    if (compareCards(cards[i - 1], cards[i]) > 0) {
      return [...cards]..sort(compareCards);
    }
  }
  return cards;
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

// Describes a turn action.
@immutable
class TichuTurn {
  final TurnType type;
  final List<Card> cards;
  final double value;

  // NOTE: The user is responsible that the type and cards do match together.

  TichuTurn(this.type, this.cards) : value = getValue(type, cards);

  /// No turn: an empty trick (type [TurnType.none]).
  TichuTurn.invalid() : this(TurnType.none, const []);

  /// Whether this is [TichuTurn.invalid] (cards that make no play, an empty
  /// trick), without comparing card lists.
  bool get isInvalid => type == TurnType.none && cards.isEmpty;

  /// The turn's rank value: the highest card value (a full house takes its
  /// triplet's value, a bomb its [bombValue]). One pass over
  /// [cards] (the hot path of the move generator), the same values as
  /// reading them off the cards sorted by [compareCards].
  /// A bomb's value: four of a kind its rank, a straight flush 20 per card
  /// beyond four plus its top card, so a longer one beats a shorter one and
  /// every straight flush beats four of a kind.
  static double bombValue(int length, double top) =>
      length == 4 ? top : 20.0 * (length - 4) + top;

  static double getValue(TurnType type, List<Card> cards) {
    switch (type) {
      case TurnType.empty || TurnType.dog:
        return 1;
      case TurnType.none:
        return 0;
      case _:
    }
    var high = cards.first.value;
    var low = high;
    for (var i = 1; i < cards.length; i++) {
      final v = cards[i].value;
      if (v > high) high = v;
      if (v < low) low = v;
    }
    switch (type) {
      case TurnType.bomb:
        return bombValue(cards.length, high);
      case TurnType.fullHouse:
        var atHigh = 0;
        for (final card in cards) {
          if (card.value == high) atHigh++;
        }
        return atHigh == 3 ? high : low;
      case _:
        return high;
    }
  }

  @override
  bool operator ==(Object other) {
    if (other is! TichuTurn ||
        value != other.value ||
        type != other.type ||
        cards.length != other.cards.length) {
      return false;
    }

    final sortedCards = inOrder(cards);
    final sortedOtherCards = inOrder(other.cards);

    return _listEquals(sortedCards, sortedOtherCards);
  }

  @override
  int get hashCode => type.index + value.toInt() * 10;
}

bool _listEquals<T>(List<T> a, List<T> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// The top play of the trick and the wish in force.
@immutable
class DeckState {
  final TichuTurn turn;
  final CardFace wish;

  const DeckState(this.turn, this.wish);

  /// No play yet: the next player leads.
  DeckState.empty([this.wish = CardFace.none]) : turn = _emptyTurn;

  static final TichuTurn _emptyTurn = TichuTurn(TurnType.empty, const []);

  /// Whether the next player leads: anything may be played, but not passed.
  bool get isLead => turn.type == TurnType.empty || turn.type == TurnType.none;
}
