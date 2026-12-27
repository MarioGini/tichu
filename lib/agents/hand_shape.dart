import 'dart:typed_data';

import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// Cheap combinatorial summary of a hand, computed from rank histograms
/// (no move generation). Used for the `hand_structure` group and for the
/// hand remaining after an action.
class HandShape {
  int singles = 0;
  int pairs = 0;
  int triplets = 0;
  int bombs = 0;
  int longestRun = 0;
  int longestPairRun = 0;
  bool hasStraight = false;
  int estPlays = 0;
  int controls = 0;
  int lowSingles = 0;

  HandShape(Hand hand) {
    final two = hand.atLeast(2);
    final three = hand.atLeast(3);
    final quadRanks = hand.atLeast(4);
    final singleRanks = hand.atLeast(1) & ~two;
    final pairRanks = two & ~three;
    final tripletRanks = three & ~quadRanks;
    final phoenix = hand.hasPhoenix;
    final dragon = hand.holds(CardFace.dragon);
    final mahJong = hand.holds(CardFace.mahJong);
    final dog = hand.holds(CardFace.dog);

    final pairs = bitCount(pairRanks);
    final triplets = bitCount(tripletRanks);
    final quads = bitCount(quadRanks);
    var singles = bitCount(singleRanks);
    var lowSingles = bitCount(singleRanks & _lowRanks);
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
    var straightFlushes = 0;
    for (var color = 0; hand.hasFlush && color < 4; color++) {
      if (Hand.runsOfFive(hand.suit(color)) != 0) straightFlushes++;
    }

    // Longest straight (mahjong = rank 1), phoenix may fill one gap.
    final held = hand.atLeast(1) | (mahJong ? 2 : 0);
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
        bestRunSingles = bitCount((once & ((1 << end) - 1)) >> start);
      }
    }

    // Longest run of ranks held twice or more.
    var longestPairRun = 0;
    for (var m = two; m != 0; m &= m >> 1) {
      longestPairRun++;
    }

    final hasStraight = longestRun >= 5;
    var est = groups;
    if (hasStraight) est -= bestRunSingles > 1 ? bestRunSingles - 1 : 0;
    est -= triplets < pairs ? triplets : pairs; // full houses
    if (est < 1) est = hand.isEmpty ? 0 : 1;

    final bombs = quads + straightFlushes;
    this.singles = singles;
    this.pairs = pairs;
    this.triplets = triplets;
    this.bombs = bombs;
    this.longestRun = longestRun;
    this.longestPairRun = longestPairRun;
    this.hasStraight = hasStraight;
    estPlays = est;
    controls = hand.count(CardFace.ace) + (dragon ? 1 : 0) + bombs;
    this.lowSingles = lowSingles;
  }

  /// The ranks 2 to 10.
  static const int _lowRanks = 0x7fc;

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
