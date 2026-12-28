import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/rules.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// The legal plays of [hand] on [deck]'s trick, passing aside: those that
/// beat it, only those with the wished rank when there are any.
///
/// Every play once by what it is (type, ranks, Phoenix or not), whatever
/// its suits. In plays of more than three cards the Phoenix only stands for a
/// card the hand lacks. The Dog is a [TurnType.single] here, as the nets
/// learned it. Of the cards of a rank a single, pair or triplet takes the ones
/// that keep the most cards in straight-flush bombs. With [everySuit] each
/// choice of suits is a play of its own (a person picks the actual cards, see
/// `GamePlayController.selectionAfterTap`).
///
/// Bots and training rows depend on the order: singles, pairs, triplets,
/// straights, pair straights, full houses, bombs on a lead; else the plays of
/// the trick's type and then the bombs. Straights, pair straights (short to
/// long) and full houses go from high to low, the others from low to high.
List<TichuTurn> generateLegalTurns(
  DeckState deck,
  Hand hand, {
  bool everySuit = false,
}) {
  final turns = _Plays(hand, everySuit: everySuit).on(deck.turn);
  if (!hand.holds(deck.wish)) return turns;
  final wished = [
    for (final turn in turns)
      if (turn.hand.holds(deck.wish)) turn,
  ];
  return wished.isEmpty ? turns : wished;
}

/// The bombs of [hand]: of straight flushes in one another only the longest.
List<TichuTurn> bombsOf(Hand hand) =>
    (_Plays(hand).._bombs(double.negativeInfinity)).turns;

class _Plays {
  _Plays(this.hand, {this.everySuit = false});

  final Hand hand;
  final bool everySuit;
  final List<TichuTurn> turns = [];

  late final bool _phoenix = hand.hasPhoenix;

  /// The cards taken for the next play, as [Hand.key1] and [Hand.key2], and
  /// the rank its Phoenix stands for.
  int _key1 = 0;
  int _key2 = 0;
  int _wild = 0;

  /// Takes the cards of rank [v] in [colors].
  void _take(int v, int colors) {
    _key1 |= (colors & 1 | (colors & 2) << 12) << (v - 2);
    _key2 |= (colors >> 2 & 1 | (colors & 8) << 10) << (v - 2);
  }

  /// Takes the [n] highest-coloured cards of rank [v] (1: the Mah Jong), the
  /// Phoenix for a missing one; returns their colours.
  int _takeHighest(int v, int n) {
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
      colors &= colors - 1;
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
    final above = top.value;
    final length = top.length;
    switch (top.type) {
      case TurnType.none || TurnType.empty || TurnType.dog:
        _singles(any, top);
        _sets(2, any);
        _sets(3, any);
        for (var n = 5; _straights(n, any); n++) {}
        for (var n = 2; _pairStraights(n, any); n++) {}
        _fullHouses(any);
      case TurnType.single:
        _singles(above, top);
      case TurnType.pair:
        _sets(2, above);
      case TurnType.triplet:
        _sets(3, above);
      case TurnType.straight:
        _straights(length, above);
      case TurnType.pairStraight:
        _pairStraights(length ~/ 2, above);
      case TurnType.fullHouse:
        _fullHouses(above);
      case TurnType.bomb:
    }
    _bombs(top.type == TurnType.bomb ? above : any);
    return turns;
  }

  void _singles(double above, TichuTurn top) {
    if (hand.hasMahJong && above < 1) turns.add(_special(CardFace.mahJong));
    _sets(1, above);
    if (hand.hasDragon && above < 25) turns.add(_special(CardFace.dragon));
    if (hand.hasDog && above < 0) turns.add(_special(CardFace.dog));
    if (!_phoenix) return;
    if (phoenixOn(top) case final card?) turns.add(singleTurn(card));
  }

  static TichuTurn _special(CardFace face) => rankTurn(face.index, _phoenixSet);

  /// The singles, pairs or triplets ([size]) of each rank, then with the
  /// Phoenix.
  void _sets(int size, double above) {
    final wild = _phoenix && size > 1;
    var ranks = hand.atLeast(wild ? size - 1 : size) & Hand.ranksAbove(above);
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
      if (everySuit) {
        turns.add(rankTurn(v, colors | phoenix));
        continue;
      }
      if (!hand.hasFlush) {
        best = colors;
        break;
      }
      final kept = _flushCardsWithout(v, colors);
      if (kept > bestKept) {
        best = colors;
        bestKept = kept;
      }
    }
    if (best != 0) turns.add(rankTurn(v, best | phoenix));
  }

  /// The number of cards in straight flushes once the cards of rank [v] in
  /// [colors] are gone.
  int _flushCardsWithout(int v, int colors) {
    var kept = 0;
    for (var color = 0; color < 4; color++) {
      final suit = hand.suit(color) & ~((colors >> color & 1) << v);
      final m = Hand.runsOfFive(suit);
      kept += bitCount(m | m << 1 | m << 2 | m << 3 | m << 4);
    }
    return kept;
  }

  /// Straights take the highest-coloured card of each rank. One that is all
  /// in one suit (a bomb) takes another card of its lowest rank that has one,
  /// and is left out when none has. Whether there are any straights of
  /// [length], and so perhaps longer ones.
  bool _straights(int length, double above) {
    final all = hand.valuesOf(TurnType.straight, length);
    var tops = all & Hand.ranksAbove(above);
    for (; tops != 0; tops ^= 1 << tops.bitLength - 1) {
      final top = tops.bitLength - 1;
      var suit = 15;
      for (var v = top; v > top - length; v--) {
        suit &= _takeHighest(v, 1);
      }
      for (var v = top - length + 1; suit != 0; v++) {
        if (v > top) {
          _clear();
          break;
        }
        final others = hand.colorsOf(v) & ~suit;
        if (others == 0) continue;
        _clear();
        for (var w = top; w > top - length; w--) {
          _take(w, w == v ? others & -others : suit);
        }
        suit = 0;
      }
      if (_key1 | _key2 != 0) _play(TurnType.straight, top.toDouble());
    }
    return all != 0;
  }

  bool _pairStraights(int pairs, double above) {
    final all = hand.valuesOf(TurnType.pairStraight, 2 * pairs);
    var tops = all & Hand.ranksAbove(above);
    for (; tops != 0; tops ^= 1 << tops.bitLength - 1) {
      final top = tops.bitLength - 1;
      for (var v = top; v > top - pairs; v--) {
        _takeHighest(v, 2);
      }
      _play(TurnType.pairStraight, top.toDouble());
    }
    return all != 0;
  }

  void _fullHouses(double above) {
    var triplets = hand.valuesOf(TurnType.triplet, 3) & Hand.ranksAbove(above);
    for (; triplets != 0; triplets ^= 1 << triplets.bitLength - 1) {
      final t = triplets.bitLength - 1;
      var pairs = hand.pairsWith(t);
      for (; pairs != 0; pairs ^= 1 << pairs.bitLength - 1) {
        final p = pairs.bitLength - 1;
        _takeHighest(t, 3);
        _takeHighest(p, 2);
        _play(TurnType.fullHouse, t.toDouble());
      }
    }
  }

  void _bombs(double above) {
    var four = hand.atLeast(4) & Hand.ranksAbove(above);
    for (; four != 0; four &= four - 1) {
      turns.add(rankTurn((four & -four).bitLength - 1, 15));
    }
    if (!hand.hasFlush) return;
    for (var color = 0; color < 4; color++) {
      final suit = hand.suit(color);
      for (var top = 14; top >= 6; top--) {
        var bottom = top;
        while (suit & (1 << bottom) != 0) {
          bottom--;
        }
        final length = top - bottom;
        final value = TichuTurn.bombValue(length, top.toDouble());
        if (length >= 5 && value > above) {
          for (var v = top; v > bottom; v--) {
            _take(v, 1 << color);
          }
          _play(TurnType.bomb, value);
        }
        if (length > 0) top = bottom;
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
    _rankTurns[v * 32 + colors] ??= TichuTurn(
      switch (bitCount(colors)) {
        1 => TurnType.single,
        2 => TurnType.pair,
        3 => TurnType.triplet,
        _ => TurnType.bomb,
      },
      List.unmodifiable([
        for (var color = 4; color >= 0; color--)
          if (colors & (1 << color) != 0) cardOf(v, color),
      ]),
    );
