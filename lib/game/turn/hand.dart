import 'package:meta/meta.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// A set of cards of the deck, as two integers of 28 bits (exact on the web):
/// [key1] holds the black and the green ranks, the Dragon and the Phoenix,
/// [key2] the red and the blue ranks, the Dog and the Mah Jong.
///
/// The masks the methods take and return have bit v for rank v, 2 to 14, and
/// bit 1 for the Mah Jong. The Phoenix has no value in a hand.
///
/// Hands never change, so states, snapshots and searches share them. They
/// list their [cards] in one order, by face and then colour.
@immutable
class Hand extends Iterable<Card> {
  /// [cards], leaving out any that are not of the deck.
  factory Hand(Iterable<Card> cards) {
    var one = 0;
    var two = 0;
    for (final card in cards) {
      final bit = _bits[card.face.index * 5 + card.color.index];
      if (bit < 28) {
        one |= 1 << bit;
      } else if (bit < 56) {
        two |= 1 << (bit - 28);
      }
    }
    return Hand.ofKeys(one, two);
  }

  Hand.ofKeys(this.key1, this.key2) : length = bitCount(key1) + bitCount(key2);

  static final Hand empty = Hand.ofKeys(0, 0);

  final int key1;
  final int key2;

  @override
  final int length;

  /// Not by the iterator, which would list the [cards].
  @override
  bool get isEmpty => length == 0;

  @override
  bool get isNotEmpty => length != 0;

  /// The ranks in the colour of index [color] (0 to 3).
  int suit(int color) =>
      ((color < 2 ? key1 : key2) >> (color & 1) * 13 & 0x1fff) << 2;

  /// The cards of either hand.
  Hand operator |(Hand other) =>
      Hand.ofKeys(key1 | other.key1, key2 | other.key2);

  /// This hand without the cards of [other].
  Hand operator -(Hand other) =>
      Hand.ofKeys(key1 & ~other.key1, key2 & ~other.key2);

  bool containsAll(Hand other) =>
      other.key1 & ~key1 == 0 && other.key2 & ~key2 == 0;

  /// The cards of the deck that are not in this hand.
  Hand get rest => Hand.ofKeys(key1 ^ _allBits, key2 ^ _allBits);

  /// Whether this hand holds [element], whatever the Phoenix stands for.
  @override
  bool contains(Object? element) =>
      element is Card && containsAll(Hand([element]));

  bool holds(CardFace face) =>
      key1 & _faces1[face.index] | key2 & _faces2[face.index] != 0;

  bool get hasPhoenix => key1 & 1 << 27 != 0;
  bool get hasDragon => key1 & 1 << 26 != 0;
  bool get hasDog => key2 & 1 << 26 != 0;
  bool get hasMahJong => key2 & 1 << 27 != 0;

  /// The ranks held at least [n] times (1 to 4).
  int atLeast(int n) {
    final both1 = key1 & key1 >> 13;
    final any1 = key1 | key1 >> 13;
    final both2 = key2 & key2 >> 13;
    final any2 = key2 | key2 >> 13;
    final ranks = switch (n) {
      1 => any1 | any2,
      2 => both1 | both2 | any1 & any2,
      3 => both1 & any2 | both2 & any1,
      _ => both1 & both2,
    };
    return (ranks & 0x1fff) << 2;
  }

  /// The ranks above [value].
  static int ranksAbove(double value) => value < 2
      ? 0x7ffc
      : value >= 14
      ? 0
      : 0x7fff & ~((2 << value.floor()) - 1);

  /// The colours of the cards of rank [v], bit c for the colour of index c.
  int colorsOf(int v) {
    final one = key1 >> (v - 2);
    final two = key2 >> (v - 2);
    return one & 1 | one >> 12 & 2 | (two & 1 | two >> 12 & 2) << 2;
  }

  /// The number of cards of [face].
  int count(CardFace face) =>
      bitCount(key1 & _faces1[face.index]) +
      bitCount(key2 & _faces2[face.index]);

  /// The values of the plays of [type] with [length] cards this hand can
  /// make of its ranks and the Phoenix, one bit each (a straight's is its top
  /// rank, a full house's its triplet). Straights of one suit count.
  int valuesOf(TurnType type, int length) {
    final wild = hasPhoenix ? 1 : 0;
    switch (type) {
      case TurnType.single:
        return atLeast(1);
      case TurnType.pair:
        return atLeast(2 - wild);
      case TurnType.triplet:
        return atLeast(3 - wild);
      case TurnType.fullHouse:
        var triplets = 0;
        for (var t = 2; t <= 14; t++) {
          if (pairsWith(t) != 0) triplets |= 1 << t;
        }
        return triplets;
      case TurnType.straight:
        // The Phoenix is never the Mah Jong.
        final held = atLeast(1) | (hasMahJong ? 2 : 0);
        return _runTops(held, wild == 0 ? 0 : 0x7ffc, length);
      case TurnType.pairStraight:
        return _runTops(atLeast(2), wild == 0 ? 0 : atLeast(1), length ~/ 2);
      case _:
        return 0;
    }
  }

  /// The ranks of the pairs that make a full house with a triplet of [t].
  /// Of two pairs and the Phoenix only the higher makes a triplet: it beats
  /// all that the lower one does.
  int pairsWith(int t) {
    final bit = 1 << t;
    if (atLeast(3) & bit != 0) return atLeast(hasPhoenix ? 1 : 2) & ~bit;
    return hasPhoenix && atLeast(2) & bit != 0 ? atLeast(2) & (bit - 1) : 0;
  }

  /// The tops of the runs of [length] ranks of [mask], in which one rank of
  /// [filler] may take the place of one.
  static int _runTops(int mask, int filler, int length) {
    var natural = mask;
    var filled = filler;
    for (var n = 1; n < length; n++) {
      filled = filled << 1 & mask | natural << 1 & filler;
      natural = natural << 1 & mask;
    }
    return natural | filled;
  }

  /// The length of the longest run of ranks in [mask], in which one rank of
  /// [filler] may take the place of one.
  static int longestRun(int mask, [int filler = 0]) {
    var n = 0;
    while (_runTops(mask, filler, n + 1) != 0) {
      n++;
    }
    return n;
  }

  /// Whether some colour holds five ranks in a row.
  late final bool hasFlush = _flush(key1) || _flush(key2);

  /// For the two colours of a key: their runs of five start at 2 to 10.
  static bool _flush(int key) => runsOfFive(key) & 0x3fe1ff != 0;

  bool get hasBomb => hasFlush || atLeast(4) != 0;

  /// The lowest ranks of the runs of five in [mask].
  static int runsOfFive(int mask) =>
      mask & mask >> 1 & mask >> 2 & mask >> 3 & mask >> 4;

  /// The cards by face and colour ([CardFace], [CardColor]).
  late final List<Card> cards = List.unmodifiable([
    if (hasMahJong) cardOf(1, 4),
    for (var ranks = atLeast(1); ranks != 0; ranks &= ranks - 1)
      for (var c = colorsOf((ranks & -ranks).bitLength - 1); c != 0; c &= c - 1)
        cardOf((ranks & -ranks).bitLength - 1, (c & -c).bitLength - 1),
    if (hasDragon) cardOf(CardFace.dragon.index, 4),
    if (hasPhoenix) cardOf(CardFace.phoenix.index, 4),
    if (hasDog) cardOf(CardFace.dog.index, 4),
  ]);

  @override
  Iterator<Card> get iterator => cards.iterator;

  @override
  bool operator ==(Object other) =>
      other is Hand && key1 == other.key1 && key2 == other.key2;

  @override
  int get hashCode => Object.hash(key1, key2);
}

const int _allBits = 0xfffffff;

/// The bit of each card (28 on: in [Hand.key2]) by face * 5 + colour; 63 for
/// what is no card of the deck.
final List<int> _bits = [
  for (final face in CardFace.values)
    for (final color in CardColor.values)
      if (face.isRank && color != CardColor.special)
        (color.index ~/ 2) * 28 + (color.index % 2) * 13 + face.index - 2
      else if (color == CardColor.special)
        switch (face) {
          CardFace.dragon => 26,
          CardFace.phoenix => 27,
          CardFace.dog => 54,
          CardFace.mahJong => 55,
          _ => 63,
        }
      else
        63,
];

/// The bits of the cards of each face in the two keys.
final List<int> _faces1 = [for (final face in CardFace.values) _face(face, 0)];
final List<int> _faces2 = [for (final face in CardFace.values) _face(face, 28)];

int _face(CardFace face, int key) => [
  for (var color = 0; color < 5; color++) _bits[face.index * 5 + color] - key,
].where((bit) => bit >= 0 && bit < 28).fold(0, (mask, bit) => mask | 1 << bit);

/// The number of bits of [mask], at most 28 bits long: summed in pairs, in
/// fours, in bytes and then all, below 2^53.
int bitCount(int mask) {
  final pairs = mask - (mask >> 1 & 0x5555555);
  final fours = (pairs & 0x3333333) + (pairs >> 2 & 0x3333333);
  return ((fours + (fours >> 4) & 0xf0f0f0f) * 0x1010101) >> 24 & 0xff;
}

final List<Card> _cards = [
  for (final face in CardFace.values)
    for (final color in CardColor.values)
      if (face.isRank && color == CardColor.special)
        Card.phoenix(Card.getValue(face))
      else
        Card(face, color),
];

/// The card of face index [face] in the colour of index [color]; a rank in
/// the special colour (4) is the Phoenix that stands for it.
Card cardOf(int face, int color) => _cards[face * 5 + color];
