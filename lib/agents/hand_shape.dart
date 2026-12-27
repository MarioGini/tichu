import 'dart:typed_data';

import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// Cheap combinatorial summary of a hand, computed from rank histograms
/// (no move generation). Used for the `hand_structure` group and for the
/// hand remaining after an action.
class HandShape {
  final int singles;
  final int pairs;
  final int triplets;
  final int bombs;
  final int longestRun;
  final int longestPairRun;
  final bool hasStraight;
  final int estPlays;
  final int controls;
  final int lowSingles;

  const HandShape({
    required this.singles,
    required this.pairs,
    required this.triplets,
    required this.bombs,
    required this.longestRun,
    required this.longestPairRun,
    required this.hasStraight,
    required this.estPlays,
    required this.controls,
    required this.lowSingles,
  });

  /// Shape of [cards] (e.g. a hand, or what remains after a play).
  factory HandShape.fromCards(Iterable<Card> cards) => HandShape.fromSlots([
    for (final c in cards)
      if (cardSlot(c) >= 0) cardSlot(c),
  ]);

  /// Shape from card slots (see [cardSlot]).
  factory HandShape.fromSlots(List<int> slots) {
    final cards = CardMasks()..addSlots(slots);
    return HandShape.fromMasks(cards);
  }

  /// Shape of the hand [cards]; without any list, for the hot paths.
  factory HandShape.fromMasks(CardMasks cards) {
    final black = cards.black;
    final green = cards.green;
    final red = cards.red;
    final blue = cards.blue;
    // The number of cards of every rank at once, in binary: add the four
    // colours bit by bit.
    final sum1 = black ^ green;
    final carry1 = black & green;
    final sum2 = red ^ blue;
    final carry2 = red & blue;
    final ones = sum1 ^ sum2;
    final carry = sum1 & sum2;
    final twos = carry1 ^ carry2 ^ carry;
    final quadRanks = carry1 & carry2;
    final singleRanks = ones & ~twos;
    final pairRanks = twos & ~ones;
    final tripletRanks = twos & ones;
    final phoenix = cards.special & CardMasks.phoenix != 0;
    final dragon = cards.special & CardMasks.dragon != 0;
    final mahJong = cards.special & CardMasks.mahJong != 0;
    final dog = cards.special & CardMasks.dog != 0;

    final pairs = _bits(pairRanks);
    final triplets = _bits(tripletRanks);
    final quads = _bits(quadRanks);
    var singles = _bits(singleRanks);
    var lowSingles = _bits(singleRanks & _lowRanks);
    var groups = singles + pairs + triplets + quads;
    if (mahJong) {
      singles++;
      lowSingles++;
      groups++;
    }
    if (dragon) {
      singles++;
      groups++;
    }
    if (dog) {
      singles++;
      groups++;
    }

    // Straight-flush bombs: any colour with >= 5 consecutive ranks.
    final straightFlushes =
        _runOf5(black) + _runOf5(green) + _runOf5(red) + _runOf5(blue);

    // Longest straight (mahjong = rank 1), phoenix may fill one gap.
    final held = black | green | red | blue | (mahJong ? 2 : 0);
    final once = singleRanks | (mahJong ? 2 : 0);
    var longestRun = 0;
    var bestRunSingles = 0;
    for (var start = 1; start <= 14; start++) {
      // A run from just after a held rank is that run minus its first
      // card (the Phoenix fills the same gap): one shorter, never longer.
      if (held & (1 << (start - 1)) != 0) continue;
      if (!phoenix && held & (1 << start) == 0) continue;
      var gapUsed = !phoenix;
      var end = start;
      for (; end <= 14; end++) {
        if (held & (1 << end) != 0) continue;
        if (gapUsed) break;
        gapUsed = true;
      }
      final len = end - start;
      if (len > longestRun) {
        longestRun = len;
        bestRunSingles = _bits((once & ((1 << end) - 1)) >> start);
      }
    }

    // Longest run of ranks held twice or more.
    var longestPairRun = 0;
    for (var m = twos | quadRanks; m != 0; m &= m >> 1) {
      longestPairRun++;
    }

    final hasStraight = longestRun >= 5;
    var est = groups;
    if (hasStraight) est -= bestRunSingles > 1 ? bestRunSingles - 1 : 0;
    est -= triplets < pairs ? triplets : pairs; // full houses
    if (est < 1) est = cards.isEmpty ? 0 : 1;

    final bombs = quads + straightFlushes;
    const ace = 1 << 14;
    return HandShape(
      singles: singles,
      pairs: pairs,
      triplets: triplets,
      bombs: bombs,
      longestRun: longestRun,
      longestPairRun: longestPairRun,
      hasStraight: hasStraight,
      estPlays: est,
      controls:
          (black & ace != 0 ? 1 : 0) +
          (green & ace != 0 ? 1 : 0) +
          (red & ace != 0 ? 1 : 0) +
          (blue & ace != 0 ? 1 : 0) +
          (dragon ? 1 : 0) +
          bombs,
      lowSingles: lowSingles,
    );
  }

  /// The ranks 2 to 10.
  static const int _lowRanks = 0x7fc;

  static int _bits(int m) {
    var n = 0;
    for (var x = m; x != 0; x &= x - 1) {
      n++;
    }
    return n;
  }

  static int _runOf5(int m) =>
      m & (m >> 1) & (m >> 2) & (m >> 3) & (m >> 4) != 0 ? 1 : 0;

  /// Write the 10 normalised shape features at [offset].
  void writeTo(Float64List out, int offset) {
    out[offset + 0] = singles / 14.0;
    out[offset + 1] = pairs / 7.0;
    out[offset + 2] = triplets / 4.0;
    out[offset + 3] = bombs >= 2 ? 1.0 : bombs / 2.0;
    out[offset + 4] = longestRun / 14.0;
    out[offset + 5] = longestPairRun / 7.0;
    out[offset + 6] = hasStraight ? 1.0 : 0.0;
    out[offset + 7] = estPlays / 14.0;
    out[offset + 8] = controls >= 6 ? 1.0 : controls / 6.0;
    out[offset + 9] = lowSingles / 14.0;
  }
}

/// A set of cards as bits: per colour its ranks (bit r for rank r, 2..14),
/// and the four special cards.
class CardMasks {
  static const int mahJong = 1;
  static const int dog = 2;
  static const int phoenix = 4;
  static const int dragon = 8;

  int black = 0;
  int green = 0;
  int red = 0;
  int blue = 0;
  int special = 0;

  bool get isEmpty => (black | green | red | blue | special) == 0;

  void clear() {
    black = 0;
    green = 0;
    red = 0;
    blue = 0;
    special = 0;
  }

  /// The cards of [other].
  void copy(CardMasks other) {
    black = other.black;
    green = other.green;
    red = other.red;
    blue = other.blue;
    special = other.special;
  }

  void addSlots(List<int> slots) {
    for (var i = 0; i < slots.length; i++) {
      toggle(slots[i]);
    }
  }

  /// Adds the card of [slot] (see [cardSlot]) if it is not in the set, else
  /// takes it out.
  void toggle(int slot) {
    if (slot < 13) {
      black ^= 4 << slot;
    } else if (slot < 26) {
      green ^= 4 << (slot - 13);
    } else if (slot < 39) {
      red ^= 4 << (slot - 26);
    } else if (slot < 52) {
      blue ^= 4 << (slot - 39);
    } else {
      special ^= 1 << (slot - 52);
    }
  }

  /// Whether the card of [slot] is in the set.
  bool has(int slot) {
    if (slot < 13) return black & (4 << slot) != 0;
    if (slot < 26) return green & (4 << (slot - 13)) != 0;
    if (slot < 39) return red & (4 << (slot - 26)) != 0;
    if (slot < 52) return blue & (4 << (slot - 39)) != 0;
    return special & (1 << (slot - 52)) != 0;
  }
}
