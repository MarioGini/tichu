import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// A set of cards of the deck: one bit mask per colour ([suit]), with bit f
/// for the card of face index f. A rank's bit is its value, 2 to 14, the Mah
/// Jong's is 1. The Phoenix has no value in a hand.
///
/// Hands never change ([plus] and [minus] make new ones), so states,
/// snapshots and searches share them. They list their [cards] in one
/// order, by face and then colour.
@immutable
class Hand extends Iterable<Card> {
  factory Hand(Iterable<Card> cards) => empty.plus(cards);

  Hand._(this._suits, this.length);

  static final Hand empty = Hand._(Int32List(5), 0);

  /// By [CardColor] index.
  final Int32List _suits;

  @override
  final int length;

  /// Not by the iterator, which would list the [cards].
  @override
  bool get isEmpty => length == 0;

  @override
  bool get isNotEmpty => length != 0;

  /// The cards of the colour of index [color], 4 for the special cards.
  int suit(int color) => _suits[color];

  /// Element by element: natively a `fromList` of five costs more than the
  /// rest of [plus] and [minus].
  Int32List _copy() => Int32List(5)
    ..[0] = _suits[0]
    ..[1] = _suits[1]
    ..[2] = _suits[2]
    ..[3] = _suits[3]
    ..[4] = _suits[4];

  /// This hand and those of [cards] that are cards of the deck.
  Hand plus(Iterable<Card> cards) {
    final suits = _copy();
    var n = length;
    for (final card in cards) {
      final bit = 1 << card.face.index;
      final color = card.color.index;
      if (_deck[color] & ~suits[color] & bit == 0) continue;
      suits[color] |= bit;
      n++;
    }
    return Hand._(suits, n);
  }

  /// The cards of this hand and of [other], which share none.
  Hand operator |(Hand other) => Hand._(
    Int32List.fromList([
      for (var c = 0; c < 5; c++) _suits[c] | other._suits[c],
    ]),
    length + other.length,
  );

  /// The cards of the deck that are not in this hand.
  Hand get rest => Hand._(
    Int32List.fromList([for (var c = 0; c < 5; c++) _deck[c] & ~_suits[c]]),
    56 - length,
  );

  /// This hand without [cards].
  Hand minus(Iterable<Card> cards) {
    final suits = _copy();
    var n = length;
    for (final card in cards) {
      final bit = 1 << card.face.index;
      if (suits[card.color.index] & bit == 0) continue;
      suits[card.color.index] ^= bit;
      n--;
    }
    return Hand._(suits, n);
  }

  /// Whether this hand holds [element], whatever the Phoenix stands for.
  @override
  bool contains(Object? element) =>
      element is Card &&
      _suits[element.color.index] & (1 << element.face.index) != 0;

  bool holds(CardFace face) =>
      (_suits[0] | _suits[1] | _suits[2] | _suits[3] | _suits[4]) &
          (1 << face.index) !=
      0;

  bool get hasPhoenix => _suits[4] & (1 << _phoenix) != 0;

  /// The ranks held at least [n] times (1 to 4).
  int atLeast(int n) {
    final both = _suits[0] & _suits[1];
    final any = _suits[0] | _suits[1];
    final both2 = _suits[2] & _suits[3];
    final any2 = _suits[2] | _suits[3];
    return switch (n) {
      1 => any | any2,
      2 => both | both2 | any & any2,
      3 => both & any2 | both2 & any,
      _ => both & both2,
    };
  }

  /// The colours of the cards of rank [v], bit c for the colour of index c.
  int colorsOf(int v) =>
      (_suits[0] >> v & 1) |
      (_suits[1] >> v & 1) << 1 |
      (_suits[2] >> v & 1) << 2 |
      (_suits[3] >> v & 1) << 3;

  /// The number of cards of [face].
  int count(CardFace face) =>
      (_suits[0] >> face.index & 1) +
      (_suits[1] >> face.index & 1) +
      (_suits[2] >> face.index & 1) +
      (_suits[3] >> face.index & 1) +
      (_suits[4] >> face.index & 1);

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
        final held = atLeast(1) | _suits[4] & _mahJong;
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
  late final bool hasFlush =
      runsOfFive(_suits[0]) |
          runsOfFive(_suits[1]) |
          runsOfFive(_suits[2]) |
          runsOfFive(_suits[3]) !=
      0;

  bool get hasBomb => hasFlush || atLeast(4) != 0;

  /// The lowest ranks of the runs of five in [mask].
  static int runsOfFive(int mask) =>
      mask & mask >> 1 & mask >> 2 & mask >> 3 & mask >> 4;

  /// The cards by face and colour ([CardFace], [CardColor]).
  late final List<Card> cards = List.unmodifiable([
    for (var face = 1; face <= _dog; face++)
      for (var color = 0; color < 5; color++)
        if (_suits[color] & (1 << face) != 0) cardOf(face, color),
  ]);

  @override
  Iterator<Card> get iterator => cards.iterator;

  /// This hand as two integers of 28 bits, for hash tables.
  int get key1 =>
      _suits[0] >> 2 | _suits[1] >> 2 << 13 | (_suits[4] >> 15 & 3) << 26;
  int get key2 =>
      _suits[2] >> 2 |
      _suits[3] >> 2 << 13 |
      (_suits[4] >> 17 & 1) << 26 |
      (_suits[4] >> 1 & 1) << 27;

  @override
  bool operator ==(Object other) =>
      other is Hand && key1 == other.key1 && key2 == other.key2;

  @override
  int get hashCode => Object.hash(key1, key2);
}

/// The cards of the deck, by colour like a hand: the ranks and the specials.
const List<int> _deck = [0x7ffc, 0x7ffc, 0x7ffc, 0x7ffc, 0x38002];

const int _mahJong = 2;
const int _phoenix = 16;
const int _dog = 17;

/// The number of bits of [mask].
int bitCount(int mask) {
  var n = 0;
  for (var m = mask; m != 0; m &= m - 1) {
    n++;
  }
  return n;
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
