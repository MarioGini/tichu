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
      if (holdsFace(turn.cards, deck.wish)) turn,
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

  List<TichuTurn> on(TichuTurn top) {
    const any = double.negativeInfinity;
    final above = top.value;
    final length = top.cards.length;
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
    void special(CardFace face) {
      if (hand.holds(face) && Card.getValue(face) > above) {
        turns.add(rankTurn(face.index, _special));
      }
    }

    special(CardFace.mahJong);
    _sets(1, above);
    special(CardFace.dragon);
    special(CardFace.dog);
    if (!_phoenix) return;
    if (phoenixOn(top) case final card?) turns.add(singleTurn(card));
  }

  /// The singles, pairs or triplets ([size]) of each rank, then with the
  /// Phoenix.
  void _sets(int size, double above) {
    final ranks = hand.atLeast(_phoenix && size > 1 ? size - 1 : size);
    for (var v = 2; v <= 14; v++) {
      if (ranks & (1 << v) == 0 || v <= above) continue;
      _set(v, size, 0);
      if (_phoenix && size > 1) _set(v, size - 1, _special);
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
    final tops = hand.valuesOf(TurnType.straight, length);
    for (var top = 14; tops != 0 && top > above && top >= length; top--) {
      if (tops & (1 << top) == 0) continue;
      final cards = [for (var v = top; v > top - length; v--) _highestOf(v)];
      if (_breakSuit(cards)) {
        turns.add(TichuTurn(TurnType.straight, cards));
      }
    }
    return tops != 0;
  }

  Card _highestOf(int v) {
    final colors = hand.colorsOf(v);
    return cardOf(v, colors == 0 ? 4 : colors.bitLength - 1);
  }

  bool _breakSuit(List<Card> cards) {
    final color = cards.first.color;
    if (cards.any((card) => card.color != color)) return true;
    for (var i = cards.length - 1; i >= 0; i--) {
      final v = cards[i].face.index;
      final others = hand.colorsOf(v) & ~(1 << color.index);
      if (others == 0) continue;
      cards[i] = cardOf(v, (others & -others).bitLength - 1);
      return true;
    }
    return false;
  }

  bool _pairStraights(int pairs, double above) {
    final tops = hand.valuesOf(TurnType.pairStraight, 2 * pairs);
    for (var top = 14; tops != 0 && top > above && top > pairs; top--) {
      if (tops & (1 << top) == 0) continue;
      turns.add(
        TichuTurn(TurnType.pairStraight, [
          for (var v = top; v > top - pairs; v--) ..._highest(v, 2),
        ]),
      );
    }
    return tops != 0;
  }

  void _fullHouses(double above) {
    final triplets = hand.valuesOf(TurnType.triplet, 3);
    for (var t = 14; t >= 2 && t > above; t--) {
      if (triplets & (1 << t) == 0) continue;
      final pairs = hand.pairsWith(t);
      for (var p = 14; p >= 2; p--) {
        if (pairs & (1 << p) == 0) continue;
        turns.add(
          TichuTurn(TurnType.fullHouse, [..._highest(t, 3), ..._highest(p, 2)]),
        );
      }
    }
  }

  void _bombs(double above) {
    final four = hand.atLeast(4);
    for (var v = 2; four != 0 && v <= 14; v++) {
      if (four & (1 << v) != 0 && v > above) turns.add(rankTurn(v, 15));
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
        if (length >= 5 &&
            TichuTurn.bombValue(length, top.toDouble()) > above) {
          turns.add(
            TichuTurn(TurnType.bomb, [
              for (var v = top; v > bottom; v--) cardOf(v, color),
            ]),
          );
        }
        if (length > 0) top = bottom;
      }
    }
  }

  /// The [n] highest-coloured cards of rank [v] (1: the Mah Jong), highest
  /// first; the Phoenix makes up for a missing one.
  List<Card> _highest(int v, int n) {
    final cards = <Card>[];
    if (v == 1 || bitCount(hand.colorsOf(v)) < n) cards.add(cardOf(v, 4));
    for (var color = 3; cards.length < n; color--) {
      if (hand.suit(color) & (1 << v) != 0) cards.add(cardOf(v, color));
    }
    return cards;
  }
}

/// The bit of the special colour in a set of colours: the Phoenix.
const int _special = 16;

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
