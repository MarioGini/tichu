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

/// A hand indexed by face, value and colour, and its rank masks.
class _HandMasks {
  /// The cards of each face index, in the order of the hand (four slots
  /// per face).
  final List<Card?> _byFace = List<Card?>.filled(
    CardFace.values.length * _suits,
    null,
  );

  /// The number of cards of each face index.
  final Uint8List _count = Uint8List(CardFace.values.length);

  /// The faces other than the Phoenix in the order of their first card in
  /// the hand.
  final Uint8List _faceOrder = Uint8List(CardFace.values.length);
  int _faces = 0;

  /// The rank cards by value and colour (value * 4 + colour).
  final List<Card?> _byColor = List<Card?>.filled((_ace + 1) * _suits, null);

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
  final Int32List _seen = Int32List(256);

  void load(List<Card> hand) {
    for (var i = 0; i < _faces; i++) {
      final face = _faceOrder[i];
      _count[face] = 0;
      for (var k = 0; k < _suits; k++) {
        _byFace[face * _suits + k] = null;
        if (face <= _ace) _byColor[face * _suits + k] = null;
      }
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
      _byFace[face * _suits + n] = card;
      _count[face] = n + 1;
      if (face >= _two && face <= _ace) {
        _combinable++;
        final bit = 1 << face;
        _four |= _tripled & bit;
        _tripled |= _paired & bit;
        _paired |= _held & bit;
        _held |= bit;
        final color = card.color.index;
        _byColor[face * _suits + color] = card;
        _suitMask[color] |= 1 << face;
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

  /// The card of value [v] (2..14) and colour [color], held.
  Card _card(int v, int color) => _byColor[v * _suits + color]!;

  /// The highest-coloured card of value [v] (the Mah Jong for 1): the one
  /// that goes in straights.
  Card _top(int v) {
    if (v == _mahJong) return _byFace[_mahJong * _suits]!;
    for (var c = _suits - 1; c >= 0; c--) {
      final card = _byColor[v * _suits + c];
      if (card != null) return card;
    }
    throw StateError('No card of value $v');
  }

  /// The [k] highest-coloured cards of value [v], highest first, added to
  /// [out].
  void _addTop(List<Card> out, int v, int k) {
    var added = 0;
    for (var c = _suits - 1; c >= 0 && added < k; c--) {
      final card = _byColor[v * _suits + c];
      if (card != null) {
        out.add(card);
        added++;
      }
    }
  }

  /// The two lowest-coloured cards of value [v], the higher first: the
  /// pair that goes in pair straights.
  void _addLowPair(List<Card> out, int v) {
    Card? lowest;
    for (var c = 0; c < _suits; c++) {
      final card = _byColor[v * _suits + c];
      if (card == null) continue;
      if (lowest == null) {
        lowest = card;
      } else {
        out
          ..add(card)
          ..add(lowest);
        return;
      }
    }
    throw StateError('No pair of value $v');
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

  int _candidates = 0;

  void _candidate(int top, int length, int phoenix) {
    _candTop[_candidates] = top;
    _candLength[_candidates] = length;
    _candPhoenix[_candidates] = phoenix;
    _candidates++;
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

  /// Pairs of each face in the order of the hand: two of its cards, then
  /// each card with the Phoenix.
  void pairs(List<TichuTurn> out, double above) {
    for (var g = 0; g < _faces; g++) {
      final face = _faceOrder[g];
      if (face < _two || face > _ace) continue;
      final n = _count[face];
      final base = face * _suits;
      if (face <= above) continue;
      for (var i = 0; i < n - 1; i++) {
        for (var j = i + 1; j < n; j++) {
          out.add(
            TichuTurn(TurnType.pair, [_byFace[base + i]!, _byFace[base + j]!]),
          );
        }
      }
      if (_phoenix) {
        for (var i = 0; i < n; i++) {
          final card = _byFace[base + i]!;
          out.add(TichuTurn(TurnType.pair, [card, Card.phoenix(card.value)]));
        }
      }
    }
  }

  /// Triplets of each face in the order of the hand: three of its cards,
  /// then two with the Phoenix.
  void triplets(List<TichuTurn> out, double above) {
    for (var g = 0; g < _faces; g++) {
      final face = _faceOrder[g];
      final n = _count[face];
      if (n < 2 || face <= above) continue;
      final base = face * _suits;
      for (var i = 0; i < n - 2; i++) {
        for (var j = i + 1; j < n - 1; j++) {
          for (var k = j + 1; k < n; k++) {
            out.add(
              TichuTurn(TurnType.triplet, [
                _byFace[base + i]!,
                _byFace[base + j]!,
                _byFace[base + k]!,
              ]),
            );
          }
        }
      }
      if (_phoenix) {
        for (var i = 0; i < n - 1; i++) {
          for (var j = i + 1; j < n; j++) {
            final card = _byFace[base + i]!;
            out.add(
              TichuTurn(TurnType.triplet, [
                card,
                _byFace[base + j]!,
                Card.phoenix(card.value),
              ]),
            );
          }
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
    var longest = 0;
    for (var c = 0; c < _candidates; c++) {
      if (_candLength[c] > longest) longest = _candLength[c];
    }
    final last = maxLength < longest ? maxLength : longest;
    for (var length = minLength; length <= last; length++) {
      var seen = 0;
      for (var c = 0; c < _candidates; c++) {
        final windows = _candLength[c] - length;
        for (var o = 0; o <= windows; o++) {
          final top = _candTop[c] - o;
          final bottom = top - length + 1;
          final p = _candPhoenix[c];
          final phoenix = p >= bottom && p <= top ? p : 0;
          final key = top * 16 + phoenix;
          if (_contains(seen, key)) continue;
          _seen[seen++] = key;
          if (top <= above) continue;
          final cards = <Card>[];
          for (var v = top; v >= bottom; v--) {
            cards.add(v == phoenix ? Card.phoenix(v.toDouble()) : _top(v));
          }
          if (phoenix != 0 || bottom == _mahJong || !_breakSuit(cards)) {
            out.add(TichuTurn(TurnType.straight, cards));
          }
        }
      }
    }
  }

  /// Whether [cards] (ranks only, highest first) are in one suit and no
  /// other card breaks it; else [cards] are left in no suit: the lowest
  /// rank with a card of another colour takes the first such card of the
  /// hand.
  bool _breakSuit(List<Card> cards) {
    final color = cards.first.color;
    for (final card in cards) {
      if (card.color != color) return false;
    }
    for (var i = cards.length - 1; i >= 0; i--) {
      final face = cards[i].face.index;
      final base = face * _suits;
      for (var k = 0; k < _count[face]; k++) {
        final other = _byFace[base + k]!;
        if (other.color != color) {
          cards[i] = other;
          return false;
        }
      }
    }
    return true;
  }

  bool _contains(int seen, int key) {
    for (var i = 0; i < seen; i++) {
      if (_seen[i] == key) return true;
    }
    return false;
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
    var longest = 0;
    for (var c = 0; c < _candidates; c++) {
      if (_candLength[c] > longest) longest = _candLength[c];
    }
    final last = maxLength < 2 * longest ? maxLength : 2 * longest;
    for (var length = minLength; length <= last; length += 2) {
      final pairs = length ~/ 2;
      var seen = 0;
      for (var c = 0; c < _candidates; c++) {
        final windows = _candLength[c] - pairs;
        for (var o = 0; o <= windows; o++) {
          final top = _candTop[c] - o;
          if (_contains(seen, top)) continue;
          _seen[seen++] = top;
          if (top <= above) continue;
          final bottom = top - pairs + 1;
          final phoenix = _candPhoenix[c];
          final cards = <Card>[];
          for (var v = top; v >= bottom; v--) {
            if (v == phoenix) {
              cards
                ..add(Card.phoenix(v.toDouble()))
                ..add(_byFace[v * _suits]!);
            } else {
              _addLowPair(cards, v);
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
      for (final mask in [_tripled & ~(1 << t), pairsOnly]) {
        for (var p = _ace; p >= _two; p--) {
          if (mask & (1 << p) == 0) continue;
          final cards = <Card>[];
          _addTop(cards, t, 3);
          _addTop(cards, p, 2);
          out.add(TichuTurn(TurnType.fullHouse, cards));
        }
      }
    }
    if (!_phoenix) return;
    for (var t = _ace; t >= _two; t--) {
      if (pairsOnly & (1 << t) == 0 || t <= above) continue;
      // Pairs and triples below it; a higher one would be the lower
      // reading of the same cards.
      final lower = (1 << t) - 1;
      for (final mask in [pairsOnly & lower, _tripled & lower]) {
        for (var p = _ace; p >= _two; p--) {
          if (mask & (1 << p) == 0) continue;
          final cards = <Card>[];
          _addTop(cards, t, 2);
          cards.add(Card.phoenix(t.toDouble()));
          _addTop(cards, p, 2);
          out.add(TichuTurn(TurnType.fullHouse, cards));
        }
      }
    }
    for (var t = _ace; t >= _two; t--) {
      if (_tripled & (1 << t) == 0 || t <= above) continue;
      for (var s = _ace; s >= _two; s--) {
        if (_single & (1 << s) == 0) continue;
        final cards = <Card>[];
        _addTop(cards, t, 3);
        final single = _byFace[s * _suits]!;
        cards
          ..add(single)
          ..add(Card.phoenix(single.value));
        out.add(TichuTurn(TurnType.fullHouse, cards));
      }
    }
  }

  /// Bombs above [above]: four of a kind in the order of the hand (its
  /// cards in the order of the hand), then per colour each maximal run of
  /// at least five, highest first.
  void bombs(List<TichuTurn> out, double above) {
    if (_four == 0 && !_suitRun) return;
    for (var g = 0; g < _faces; g++) {
      final face = _faceOrder[g];
      if (_count[face] != 4 || face <= above) continue;
      final base = face * _suits;
      out.add(
        TichuTurn(TurnType.bomb, [
          for (var k = 0; k < 4; k++) _byFace[base + k]!,
        ]),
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
            for (var v = top; v > top - length; v--) _card(v, color),
          ]),
        );
      }
    }
  }
}
