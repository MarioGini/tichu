import 'package:tichu/agents/hand_plays.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/rules.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// The plays of [hand] on [deck]'s trick that a bot chooses from, passing
/// aside: a shortlist of the `legalPlays`, from which it leaves out
/// - other cards of the same ranks: a single, pair or triplet takes the ones
///   that keep the most cards in straight-flush bombs, a full house the
///   highest colours, a straight or pair straight both: the highest colours
///   and, when they differ, those that spare the straight flushes;
/// - full houses in which the Phoenix stands for a rank the hand has enough of,
///   and of two pairs and the Phoenix the one with the lower triplet.
///
/// Bots and training rows depend on the order: singles, pairs, triplets,
/// straights, pair straights, full houses, bombs on a lead; else the plays of
/// the trick's type and then the bombs. Straights, pair straights (short to
/// long) and full houses go from high to low, the others from low to high.
List<TichuTurn> botPlays(DeckState deck, Hand hand) {
  final turns = _Plays(hand).on(deck.turn);
  if (!hand.holds(deck.wish)) return turns;
  final wished = [
    for (final turn in turns)
      if (turn.hand.holds(deck.wish)) turn,
  ];
  return wished.isEmpty ? turns : wished;
}

/// The bombs of [hand], the straight flushes inside longer ones included.
List<TichuTurn> bombsOf(Hand hand) =>
    (_Plays(hand).._bombs(double.negativeInfinity)).turns;

class _Plays {
  _Plays(this.hand);

  final Hand hand;
  final List<TichuTurn> turns = [];

  late final bool _phoenix = hand.hasPhoenix;

  /// The cards taken for the next play, as [Hand.key1] and [Hand.key2], and
  /// the rank its Phoenix stands for.
  int _key1 = 0;
  int _key2 = 0;
  int _wild = 0;

  /// Takes the cards of rank [v] in [colors], or puts back those taken.
  void _take(int v, int colors) {
    _key1 ^= (colors & 1 | (colors & 2) << 12) << (v - 2);
    _key2 ^= (colors >> 2 & 1 | (colors & 8) << 10) << (v - 2);
  }

  /// Takes [n] cards of rank [v] (1: the Mah Jong), the Phoenix for a missing
  /// one: the highest colours, after those not in [spared]. Returns their
  /// colours.
  int _takeBest(int v, int n, {int spared = 0}) {
    if (v == 1) {
      _key2 |= 1 << 27;
      return 0;
    }
    var colors = hand.colorsOf(v);
    var held = bitCount(colors);
    if (held < n) {
      _key1 |= 1 << 27;
      _wild = v;
    }
    for (; held > n; held--) {
      final drop = colors & spared != 0 ? colors & spared : colors;
      colors ^= drop & -drop;
    }
    _take(v, colors);
    return colors;
  }

  /// Adds the play of the cards taken.
  void _play(TurnType type, double value) {
    turns.add(
      TichuTurn.of(type, Hand.ofKeys(_key1, _key2), value, _wild.toDouble()),
    );
    _clear();
  }

  void _clear() => _key1 = _key2 = _wild = 0;

  List<TichuTurn> on(TichuTurn top) {
    const any = double.negativeInfinity;
    final lead = top.hand.isEmpty || top.type == TurnType.dog;
    final above = lead ? any : top.value;
    final type = top.type;

    if (lead || type == TurnType.single) _singles(above, top);
    if (lead || type == TurnType.pair) _sets(2, above);
    if (lead || type == TurnType.triplet) _sets(3, above);
    if (lead) {
      for (var n = 5; _straights(TurnType.straight, 1, n, any); n++) {}
      for (var n = 2; _straights(TurnType.pairStraight, 2, n, any); n++) {}
    } else if (type == TurnType.straight) {
      _straights(type, 1, top.length, above);
    } else if (type == TurnType.pairStraight) {
      _straights(type, 2, top.length ~/ 2, above);
    }
    if (lead || type == TurnType.fullHouse) _fullHouses(above);
    _bombs(type == TurnType.bomb ? above : any);
    return turns;
  }

  void _singles(double above, TichuTurn top) {
    if (hand.hasMahJong && above < 1) turns.add(_special(CardFace.mahJong));
    _sets(1, above);
    if (hand.hasDragon && above < 25) turns.add(_special(CardFace.dragon));
    if (hand.hasDog && above < 0) turns.add(_dog);
    if (!_phoenix) return;
    if (phoenixOn(top) case final card?) turns.add(singleTurn(card));
  }

  static final TichuTurn _dog = singleTurn(
    Card(CardFace.dog, CardColor.special),
  );

  static TichuTurn _special(CardFace face) => rankTurn(face.index, _phoenixSet);

  /// The singles, pairs or triplets ([size]) of each rank, then with the
  /// Phoenix.
  void _sets(int size, double above) {
    final wild = _phoenix && size > 1;
    var ranks = hand.atLeast(wild ? size - 1 : size) & ranksAbove(above);
    for (; ranks != 0; ranks &= ranks - 1) {
      final v = (ranks & -ranks).bitLength - 1;
      _set(v, size, 0);
      if (wild) _set(v, size - 1, _phoenixSet);
    }
  }

  void _set(int v, int size, int phoenix) {
    final held = hand.colorsOf(v);
    var best = 0;
    var bestKept = -1;
    for (final colors in _subsets[size]) {
      if (colors & ~held != 0) continue;
      final kept = hand.hasFlush ? _flushCardsWithout(v, colors) : 0;
      if (kept > bestKept) {
        best = colors;
        bestKept = kept;
      }
      if (!hand.hasFlush) break;
    }
    if (best != 0) turns.add(rankTurn(v, best | phoenix));
  }

  /// The number of cards in straight flushes once the cards of rank [v] in
  /// [colors] are gone.
  int _flushCardsWithout(int v, int colors) {
    var kept = 0;
    for (var color = 0; color < 4; color++) {
      final suit = hand.suit(color) & ~((colors >> color & 1) << v);
      kept += bitCount(_flushRanks(suit));
    }
    return kept;
  }

  /// The straights ([size] 1) or pair straights (2) of so many [ranks]; with
  /// the Phoenix where a card is missing, else without and then for each rank.
  /// Whether there are any on a lead, and so perhaps longer ones.
  bool _straights(TurnType type, int size, int ranks, double above) {
    final all = hand.valuesOf(type, size * ranks);
    final full = hand.atLeast(size) | (hand.hasMahJong ? 2 : 0);
    var tops = all & ranksAbove(above);
    for (; tops != 0; tops ^= 1 << tops.bitLength - 1) {
      final top = tops.bitLength - 1;
      final run = (2 << top) - (2 << top - ranks);
      _run(type, size, ranks, top, 0);
      if (!_phoenix || run & ~full != 0) continue;
      for (var v = top; v > top - ranks && v > 1; v--) {
        _run(type, size, ranks, top, v);
      }
    }
    return all != 0;
  }

  /// The run of so many [ranks] up to [top], the Phoenix as [wild] (0: only
  /// where a card is missing): of the highest colours and, when that takes
  /// other cards, sparing the straight flushes.
  void _run(TurnType type, int size, int ranks, int top, int wild) {
    _takeRun(size, ranks, top, wild, spare: false);
    final key1 = _key1;
    final key2 = _key2;
    if (_key1 != 0 || _key2 != 0) _play(type, top.toDouble());
    if (!hand.hasFlush) return;
    _takeRun(size, ranks, top, wild, spare: true);
    final other = _key1 != key1 || _key2 != key2;
    other ? _play(type, top.toDouble()) : _clear();
  }

  /// Takes the cards of a run. A straight all in one suit (a bomb) takes
  /// another card of its lowest rank that has one; none when none has.
  void _takeRun(int size, int ranks, int top, int wild, {required bool spare}) {
    var suit = size == 1 ? 15 : 0;
    for (var v = top; v > top - ranks; v--) {
      if (v == wild) {
        _key1 |= 1 << 27;
        _wild = v;
        if (size == 1) {
          suit = 0;
          continue;
        }
      }
      final n = v == wild ? size - 1 : size;
      suit &= _takeBest(v, n, spared: spare ? _flushColors(v) : 0);
    }
    for (var v = top - ranks + 1; suit != 0 && v <= top; v++) {
      final others = hand.colorsOf(v) & ~suit;
      if (others == 0) continue;
      _take(v, suit | others & -others);
      suit = 0;
    }
    if (suit != 0) _clear();
  }

  /// The colours whose card of rank [v] is in a straight flush.
  int _flushColors(int v) {
    var colors = 0;
    for (var color = 0; color < 4; color++) {
      if (_flushRanks(hand.suit(color)) >> v & 1 != 0) colors |= 1 << color;
    }
    return colors;
  }

  /// The ranks of [suit] in its straight flushes.
  static int _flushRanks(int suit) {
    final m = Hand.runsOfFive(suit);
    return m | m << 1 | m << 2 | m << 3 | m << 4;
  }

  void _fullHouses(double above) {
    var triplets = hand.valuesOf(TurnType.triplet, 3) & ranksAbove(above);
    for (; triplets != 0; triplets ^= 1 << triplets.bitLength - 1) {
      final t = triplets.bitLength - 1;
      var pairs = hand.pairsWith(t);
      for (; pairs != 0; pairs ^= 1 << pairs.bitLength - 1) {
        final p = pairs.bitLength - 1;
        _takeBest(t, 3);
        _takeBest(p, 2);
        _play(TurnType.fullHouse, t.toDouble());
      }
    }
  }

  void _bombs(double above) {
    var four = hand.atLeast(4) & ranksAbove(above);
    for (; four != 0; four &= four - 1) {
      turns.add(rankTurn((four & -four).bitLength - 1, 15));
    }
    if (!hand.hasFlush) return;
    for (var color = 0; color < 4; color++) {
      final suit = hand.suit(color);
      for (var top = 14; top >= 6; top--) {
        var length = 0;
        while (suit >> top - length & 1 != 0) {
          length++;
        }
        for (; length >= 5; length--) {
          final value = TichuTurn.bombValue(length, top.toDouble());
          if (value <= above) break;
          for (var v = top; v > top - length; v--) {
            _take(v, 1 << color);
          }
          _play(TurnType.bomb, value);
        }
      }
    }
  }
}

/// The bit of the special colour in a set of colours: the Phoenix.
const int _phoenixSet = 16;

/// The sets of one, two and three colours, by size.
const List<List<int>> _subsets = [
  [],
  [1, 2, 4, 8],
  [3, 5, 9, 6, 10, 12],
  [7, 11, 13, 14],
];

final List<TichuTurn?> _rankTurns = List.filled(18 * 32, null);

/// The single, pair, triplet or bomb of the cards of face index [v] in
/// [colors] (bit 4: the special colour, see [cardOf]). Each is made once:
/// most turns of a playout are one of them.
TichuTurn rankTurn(int v, int colors) =>
    _rankTurns[v * 32 + colors] ??= TichuTurn.of(
      const [
        TurnType.single,
        TurnType.pair,
        TurnType.triplet,
        TurnType.bomb,
      ][bitCount(colors) - 1],
      Hand([
        for (var color = 0; color < 5; color++)
          if (colors & 1 << color != 0) cardOf(v, color),
      ]),
      Card.getValue(CardFace.values[v]),
      colors & _phoenixSet != 0 && CardFace.values[v].isRank ? v.toDouble() : 0,
    );
