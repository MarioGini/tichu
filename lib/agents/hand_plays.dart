import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// What a hand can make of its ranks, as the bots count it.
extension HandPlays on Hand {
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
}

/// The ranks above [value].
int ranksAbove(double value) => value < 2
    ? 0x7ffc
    : value >= 14
    ? 0
    : 0x7fff & ~((2 << value.floor()) - 1);

/// The tops of the runs of [length] ranks of [mask], in which one rank of
/// [filler] may take the place of one.
int _runTops(int mask, int filler, int length) {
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
int longestRun(int mask, [int filler = 0]) {
  var n = 0;
  while (_runTops(mask, filler, n + 1) != 0) {
    n++;
  }
  return n;
}
