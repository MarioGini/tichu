import 'dart:typed_data';

import 'package:tichu/game/turn/tichu_data.dart';

/// The legal plays of [hand] on [deck]'s trick, passing aside.
///
/// Works on bit masks of the hand's ranks (bit v for the rank of value v,
/// the Mah Jong 1 up to the ace 14) and builds a [TichuTurn] only for the
/// plays it returns. The plays and their order, which bots and training
/// rows depend on: singles, pairs, triplets, straights, pair straights,
/// full houses, bombs on a lead; on a trick the plays of its type that beat
/// it, then every bomb (only the higher bombs on a bomb).
///
/// [hand] holds distinct cards of the deck (as dealt, the Phoenix
/// unvalued); it is not changed.
List<TichuTurn> generateLegalTurns(DeckState deck, List<Card> hand) {
  final turns = <TichuTurn>[];
  final h = _hand..load(hand);
  final table = deck.turn;
  switch (table.type) {
    case TurnType.none || TurnType.empty || TurnType.dog:
      h
        ..singles(turns, hand, null)
        ..pairs(turns, _anything)
        ..triplets(turns, _anything)
        ..straights(turns, 5, hand.length, _anything)
        ..pairStraights(turns, 4, hand.length, _anything)
        ..fullHouses(turns, _anything)
        ..bombs(turns, _anything);
      return turns;
    case TurnType.single:
      h.singles(turns, hand, table);
    case TurnType.pair:
      h.pairs(turns, table.value);
    case TurnType.triplet:
      h.triplets(turns, table.value);
    case TurnType.straight:
      final length = table.cards.length;
      h.straights(turns, length, length, table.value);
    case TurnType.pairStraight:
      final length = table.cards.length;
      if (length.isEven) h.pairStraights(turns, length, length, table.value);
    case TurnType.fullHouse:
      h.fullHouses(turns, table.value);
    case TurnType.bomb:
      h.bombs(turns, table.value);
      return turns;
  }
  // A bomb goes on any trick but a higher bomb.
  h.bombs(turns, _anything);
  return turns;
}

/// The bound of a lead: every play is above it.
const double _anything = double.negativeInfinity;

/// One per isolate: [generateLegalTurns] loads it for each call (it does
/// not call itself, and an isolate runs one call at a time).
final _HandMasks _hand = _HandMasks();

/// Face indices of the ranks equal their values: the Mah Jong 1, two 2,
/// ..., ace 14.
const int _mahJong = 1;
const int _two = 2;
const int _ace = 14;

/// The suit colours, [CardColor.black] to [CardColor.blue] (indices 0..3).
const int _suits = 4;

/// The rank cards of the deck, by value (2..14) and colour: the plays are
/// built from these, equal to the hand's cards.
final List<Card> _rankCards = [
  for (var v = _two; v <= _ace; v++)
    for (var c = 0; c < _suits; c++)
      Card(CardFace.values[v], CardColor.values[c]),
];

Card _card(int v, int color) => _rankCards[(v - _two) * _suits + color];

final Card _mahJongCard = Card(CardFace.mahJong, CardColor.special);

/// The Phoenix played as each value 0..14.
final List<Card> _phoenixAs = [
  for (var v = 0; v <= _ace; v++) Card.phoenix(v.toDouble()),
];

/// The hand as bit masks of its values (bit v for value v, the Mah Jong 1
/// up to the ace 14), and per rank the colours of its cards in the order of
/// the hand.
class _HandMasks {
  /// The number of cards of each face index, and their colours in the
  /// order of the hand (two bits each, the first card lowest).
  final Uint8List _count = Uint8List(CardFace.values.length);
  final Uint8List _colors = Uint8List(CardFace.values.length);

  /// The faces other than the Phoenix in the order of their first card in
  /// the hand.
  final Uint8List _faceOrder = Uint8List(CardFace.values.length);
  int _faces = 0;

  /// Per colour, the values of its rank cards.
  final Int32List _suitMask = Int32List(_suits);

  /// The values held at least once (the Mah Jong included), exactly once,
  /// at least twice, at least three times and four times (ranks only).
  int _held = 0;
  int _single = 0;
  int _paired = 0;
  int _tripled = 0;
  int _four = 0;

  /// Whether some colour holds five consecutive ranks.
  bool _suitRun = false;

  bool _phoenix = false;

  /// Cards of full houses and pair straights: all but the Mah Jong, Dragon
  /// and Dog.
  int _combinable = 0;

  // Scratch of the runs and candidates of straights and pair straights.
  final Int8List _runTop = Int8List(16);
  final Int8List _runLength = Int8List(16);
  final Int8List _candTop = Int8List(64);
  final Int8List _candLength = Int8List(64);
  final Int8List _candPhoenix = Int8List(64);
  int _candidates = 0;
  final Int32List _seen = Int32List(256);

  void load(List<Card> hand) {
    for (var i = 0; i < _faces; i++) {
      _count[_faceOrder[i]] = 0;
      _colors[_faceOrder[i]] = 0;
    }
    _faces = 0;
    _suitMask.fillRange(0, _suits, 0);
    _held = 0;
    _paired = 0;
    _tripled = 0;
    _four = 0;
    _phoenix = false;
    _combinable = 0;
    for (var i = 0; i < hand.length; i++) {
      final card = hand[i];
      final face = card.face.index;
      if (card.face == CardFace.phoenix) {
        _phoenix = true;
        _combinable++;
        continue;
      }
      final n = _count[face];
      if (n == 0) _faceOrder[_faces++] = face;
      _count[face] = n + 1;
      if (face >= _two && face <= _ace) {
        final color = card.color.index;
        _colors[face] |= color << (2 * n);
        _combinable++;
        final bit = 1 << face;
        _four |= _tripled & bit;
        _tripled |= _paired & bit;
        _paired |= _held & bit;
        _held |= bit;
        _suitMask[color] |= bit;
      } else if (face == _mahJong) {
        _held |= 1 << _mahJong;
      }
    }
    _single = _held & ~_paired & ~(1 << _mahJong);
    _suitRun = false;
    for (var color = 0; color < _suits; color++) {
      final m = _suitMask[color];
      if (m & (m >> 1) & (m >> 2) & (m >> 3) & (m >> 4) != 0) _suitRun = true;
    }
  }

  /// The [i]th card of rank [v] in the order of the hand.
  Card _inHand(int v, int i) => _card(v, (_colors[v] >> (2 * i)) & 3);

  bool _holds(int v, int color) => _suitMask[color] & (1 << v) != 0;

  /// The highest-coloured card of value [v] (the Mah Jong for 1): the one
  /// that goes in straights.
  Card _top(int v) {
    if (v == _mahJong) return _mahJongCard;
    var c = _suits - 1;
    while (!_holds(v, c)) {
      c--;
    }
    return _card(v, c);
  }

  /// Puts the [k] highest-coloured cards of value [v], highest first, into
  /// [out] from [at]; returns the index after them.
  int _putTop(List<Card> out, int at, int v, int k) {
    var i = at;
    for (var c = _suits - 1; i < at + k; c--) {
      if (_holds(v, c)) out[i++] = _card(v, c);
    }
    return i;
  }

  /// Puts the two lowest-coloured cards of value [v], the higher first (the
  /// pair that goes in pair straights), into [out] at [at].
  void _putLowPair(List<Card> out, int at, int v) {
    var c = 0;
    while (!_holds(v, c)) {
      c++;
    }
    out[at + 1] = _card(v, c);
    c++;
    while (!_holds(v, c)) {
      c++;
    }
    out[at] = _card(v, c);
  }

  /// The maximal runs of consecutive values of [mask], highest first, into
  /// [_runTop] / [_runLength]; returns their number.
  int _runs(int mask) {
    var runs = 0;
    var v = _ace;
    while (v >= _mahJong) {
      if (mask & (1 << v) == 0) {
        v--;
        continue;
      }
      final top = v;
      while (v >= _mahJong && mask & (1 << v) != 0) {
        v--;
      }
      _runTop[runs] = top;
      _runLength[runs] = top - v;
      runs++;
    }
    return runs;
  }

  void _candidate(int top, int length, int phoenix) {
    _candTop[_candidates] = top;
    _candLength[_candidates] = length;
    _candPhoenix[_candidates] = phoenix;
    _candidates++;
  }

  int _longestCandidate() {
    var longest = 0;
    for (var c = 0; c < _candidates; c++) {
      if (_candLength[c] > longest) longest = _candLength[c];
    }
    return longest;
  }

  bool _contains(int seen, int key) {
    for (var i = 0; i < seen; i++) {
      if (_seen[i] == key) return true;
    }
    return false;
  }

  void singles(List<TichuTurn> out, List<Card> hand, TichuTurn? table) {
    final above = table?.value ?? _anything;
    for (final card in hand) {
      if (card.face != CardFace.phoenix && card.value > above) {
        out.add(TichuTurn(TurnType.single, [card]));
      }
    }
    if (!_phoenix) return;
    if (table == null) {
      out.add(TichuTurn(TurnType.single, const [Card.phoenix(1.5)]));
    } else if (table.cards.isNotEmpty &&
        table.cards.first.face != CardFace.dragon) {
      out.add(TichuTurn(TurnType.single, [Card.phoenix(table.value + 0.5)]));
    }
  }

  /// Pairs of each rank in the order of the hand: two of its cards, then
  /// each card with the Phoenix.
  void pairs(List<TichuTurn> out, double above) {
    for (var g = 0; g < _faces; g++) {
      final v = _faceOrder[g];
      if (v < _two || v > _ace || v <= above) continue;
      final n = _count[v];
      for (var i = 0; i < n - 1; i++) {
        for (var j = i + 1; j < n; j++) {
          out.add(TichuTurn(TurnType.pair, [_inHand(v, i), _inHand(v, j)]));
        }
      }
      if (!_phoenix) continue;
      for (var i = 0; i < n; i++) {
        out.add(TichuTurn(TurnType.pair, [_inHand(v, i), _phoenixAs[v]]));
      }
    }
  }

  /// Triplets of each rank in the order of the hand: three of its cards,
  /// then two with the Phoenix.
  void triplets(List<TichuTurn> out, double above) {
    for (var g = 0; g < _faces; g++) {
      final v = _faceOrder[g];
      final n = _count[v];
      if (n < 2 || v <= above) continue;
      for (var i = 0; i < n - 2; i++) {
        for (var j = i + 1; j < n - 1; j++) {
          for (var k = j + 1; k < n; k++) {
            out.add(
              TichuTurn(TurnType.triplet, [
                _inHand(v, i),
                _inHand(v, j),
                _inHand(v, k),
              ]),
            );
          }
        }
      }
      if (!_phoenix) continue;
      for (var i = 0; i < n - 1; i++) {
        for (var j = i + 1; j < n; j++) {
          out.add(
            TichuTurn(TurnType.triplet, [
              _inHand(v, i),
              _inHand(v, j),
              _phoenixAs[v],
            ]),
          );
        }
      }
    }
  }

  /// Straights of [minLength] to [maxLength] cards, by length, above
  /// [above]: one per list of ranks (each rank its highest-coloured card),
  /// the Phoenix filling a rank above, below or inside a run of at least
  /// four. A straight in one suit (a bomb) breaks the suit with another
  /// card of the same rank, the lowest such rank, or is left out.
  void straights(
    List<TichuTurn> out,
    int minLength,
    int maxLength,
    double above,
  ) {
    final runs = _runs(_held);
    _candidates = 0;
    for (var r = 0; r < runs; r++) {
      if (_runLength[r] >= 5) _candidate(_runTop[r], _runLength[r], 0);
    }
    if (_phoenix) {
      for (var r = 0; r < runs; r++) {
        final top = _runTop[r];
        final length = _runLength[r];
        if (length < 4) continue;
        if (top + 1 <= _ace) _candidate(top + 1, length + 1, top + 1);
        final bottom = top - length + 1;
        if (bottom - 1 >= _two) _candidate(top, length + 1, bottom - 1);
      }
      for (var r = 1; r < runs; r++) {
        final upperBottom = _runTop[r - 1] - _runLength[r - 1] + 1;
        final lowerTop = _runTop[r];
        if (lowerTop + 2 == upperBottom &&
            _runLength[r - 1] + _runLength[r] >= 4) {
          _candidate(
            _runTop[r - 1],
            _runLength[r - 1] + _runLength[r] + 1,
            lowerTop + 1,
          );
        }
      }
    }
    final longest = _longestCandidate();
    final last = maxLength < longest ? maxLength : longest;
    for (var length = minLength; length <= last; length++) {
      var seen = 0;
      for (var c = 0; c < _candidates; c++) {
        for (var o = 0; o <= _candLength[c] - length; o++) {
          final top = _candTop[c] - o;
          final bottom = top - length + 1;
          final p = _candPhoenix[c];
          final phoenix = p >= bottom && p <= top ? p : 0;
          final key = top * 16 + phoenix;
          if (_contains(seen, key)) continue;
          _seen[seen++] = key;
          if (top <= above) continue;
          final cards = List<Card>.filled(length, _mahJongCard);
          for (var i = 0; i < length; i++) {
            final v = top - i;
            cards[i] = v == phoenix ? _phoenixAs[v] : _top(v);
          }
          if (phoenix != 0 || bottom == _mahJong || !_inOneSuit(cards)) {
            out.add(TichuTurn(TurnType.straight, cards));
          }
        }
      }
    }
  }

  /// Whether [cards] (ranks only, highest first) are in one suit that no
  /// other card breaks; else, if they are in one suit, the lowest rank with
  /// a card of another colour takes the first such card of the hand.
  bool _inOneSuit(List<Card> cards) {
    final color = cards.first.color;
    for (final card in cards) {
      if (card.color != color) return false;
    }
    for (var i = cards.length - 1; i >= 0; i--) {
      final v = cards[i].face.index;
      for (var k = 0; k < _count[v]; k++) {
        final other = _inHand(v, k);
        if (other.color != color) {
          cards[i] = other;
          return false;
        }
      }
    }
    return true;
  }

  /// Pair straights of [minLength] to [maxLength] cards (even), by length,
  /// above [above]: one per top rank, each pair the two lowest-coloured
  /// cards of its rank, the Phoenix and a single card making the pair above,
  /// below or between runs of pairs.
  void pairStraights(
    List<TichuTurn> out,
    int minLength,
    int maxLength,
    double above,
  ) {
    final runs = _runs(_paired);
    _candidates = 0;
    for (var r = 0; r < runs; r++) {
      if (_runLength[r] >= 2) _candidate(_runTop[r], _runLength[r], 0);
    }
    if (_phoenix) {
      for (var r = 0; r + 1 < runs; r++) {
        final gap = _runTop[r] - _runLength[r];
        if (gap == _runTop[r + 1] + 1 && _single & (1 << gap) != 0) {
          _candidate(_runTop[r], _runLength[r] + _runLength[r + 1] + 1, gap);
        }
      }
      for (var r = 0; r < runs; r++) {
        final top = _runTop[r];
        final length = _runLength[r];
        if (top + 1 <= _ace && _single & (1 << (top + 1)) != 0) {
          _candidate(top + 1, length + 1, top + 1);
        }
        final below = top - length;
        if (below >= _two && _single & (1 << below) != 0) {
          _candidate(top, length + 1, below);
        }
      }
    }
    final longest = 2 * _longestCandidate();
    final last = maxLength < longest ? maxLength : longest;
    for (var length = minLength; length <= last; length += 2) {
      final pairs = length ~/ 2;
      var seen = 0;
      for (var c = 0; c < _candidates; c++) {
        for (var o = 0; o <= _candLength[c] - pairs; o++) {
          final top = _candTop[c] - o;
          if (_contains(seen, top)) continue;
          _seen[seen++] = top;
          if (top <= above) continue;
          final phoenix = _candPhoenix[c];
          final cards = List<Card>.filled(length, _mahJongCard);
          for (var i = 0; i < pairs; i++) {
            final v = top - i;
            if (v == phoenix) {
              cards[2 * i] = _phoenixAs[v];
              cards[2 * i + 1] = _inHand(v, 0);
            } else {
              _putLowPair(cards, 2 * i, v);
            }
          }
          out.add(TichuTurn(TurnType.pairStraight, cards));
        }
      }
    }
  }

  /// Full houses above [above], each set of cards once (of two pairs and
  /// the Phoenix only the higher reading): a triple (its three
  /// highest-coloured cards) with another triple's or a pair's two
  /// highest-coloured cards; with the Phoenix also a pair promoted to a
  /// triple with a lower pair, and a triple with a single and the Phoenix.
  void fullHouses(List<TichuTurn> out, double above) {
    if (_combinable < 5) return;
    final pairsOnly = _paired & ~_tripled;
    for (var t = _ace; t >= _two; t--) {
      if (_tripled & (1 << t) == 0 || t <= above) continue;
      _fullHouses(out, t, 3, _tripled & ~(1 << t));
      _fullHouses(out, t, 3, pairsOnly);
    }
    if (!_phoenix) return;
    for (var t = _ace; t >= _two; t--) {
      if (pairsOnly & (1 << t) == 0 || t <= above) continue;
      // Pairs and triples below it: a higher one would be the lower
      // reading of the same cards.
      final lower = (1 << t) - 1;
      _fullHouses(out, t, 2, pairsOnly & lower);
      _fullHouses(out, t, 2, _tripled & lower);
    }
    for (var t = _ace; t >= _two; t--) {
      if (_tripled & (1 << t) == 0 || t <= above) continue;
      for (var s = _ace; s >= _two; s--) {
        if (_single & (1 << s) == 0) continue;
        final cards = List<Card>.filled(5, _phoenixAs[s]);
        _putTop(cards, 0, t, 3);
        cards[3] = _inHand(s, 0);
        out.add(TichuTurn(TurnType.fullHouse, cards));
      }
    }
  }

  /// The full houses of [held] cards of value [t] (two with the Phoenix)
  /// with each pair of [pairs], highest first.
  void _fullHouses(List<TichuTurn> out, int t, int held, int pairs) {
    for (var p = _ace; p >= _two; p--) {
      if (pairs & (1 << p) == 0) continue;
      final cards = List<Card>.filled(5, _phoenixAs[t]);
      _putTop(cards, 3, p, 2);
      _putTop(cards, 0, t, held);
      out.add(TichuTurn(TurnType.fullHouse, cards));
    }
  }

  /// Bombs above [above]: four of a kind in the order of the hand (its
  /// cards in the order of the hand), then per colour each maximal run of
  /// at least five, highest first.
  void bombs(List<TichuTurn> out, double above) {
    if (_four == 0 && !_suitRun) return;
    for (var g = 0; g < _faces; g++) {
      final v = _faceOrder[g];
      if (_four & (1 << v) == 0 || v <= above) continue;
      out.add(
        TichuTurn(TurnType.bomb, [for (var k = 0; k < 4; k++) _inHand(v, k)]),
      );
    }
    if (!_suitRun) return;
    for (var color = 0; color < _suits; color++) {
      final runs = _runs(_suitMask[color]);
      for (var r = 0; r < runs; r++) {
        final top = _runTop[r];
        final length = _runLength[r];
        if (length < 5 ||
            TichuTurn.bombValue(length, top.toDouble()) <= above) {
          continue;
        }
        out.add(
          TichuTurn(TurnType.bomb, [
            for (var i = 0; i < length; i++) _card(top - i, color),
          ]),
        );
      }
    }
  }
}
