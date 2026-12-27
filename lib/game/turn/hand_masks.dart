import 'dart:typed_data';

import 'package:tichu/game/turn/tichu_data.dart';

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
final Card _dragonCard = Card(CardFace.dragon, CardColor.special);

/// The singles by face and colour and the pairs by rank and colours
/// (the second [_suits]: the Phoenix), each made once: most turns of a
/// playout are one of them. Their lists cannot be changed.
final List<TichuTurn?> _singles = List.filled(20 * 8, null);
final List<TichuTurn?> _pairs = List.filled((_ace + 1) * 32, null);
final TichuTurn _phoenixLead = TichuTurn(TurnType.single, const [
  Card.phoenix(1.5),
]);

/// The turn of the single [card] of face index [v] (not the Phoenix, whose
/// value varies).
TichuTurn _singleOf(int v, Card card) => _singles[v * 8 + card.color.index] ??=
    TichuTurn(TurnType.single, List.unmodifiable([card]));

/// The pair of value [v] in the colours [a] and [b] ([_suits]: the
/// Phoenix), the higher colour first ([compareCards]).
TichuTurn _pairOf(int v, int a, int b) {
  final high = a > b ? a : b;
  final low = a > b ? b : a;
  return _pairs[(v * 4 + low) * 8 + high] ??= TichuTurn(
    TurnType.pair,
    List.unmodifiable([
      if (high == _suits) _phoenixAs[v] else _card(v, high),
      _card(v, low),
    ]),
  );
}

/// The triplet of value [v] in the colours [a], [b] and [c] ([_suits]: the
/// Phoenix), the highest colour first ([compareCards]).
TichuTurn _tripletOf(int v, int a, int b, int c) {
  final colors = 1 << a | 1 << b | 1 << c;
  return TichuTurn(TurnType.triplet, [
    for (var color = _suits; color >= 0; color--)
      if (colors & (1 << color) != 0)
        if (color == _suits) _phoenixAs[v] else _card(v, color),
  ]);
}

final Card _dogCard = Card(CardFace.dog, CardColor.special);

/// Face indices of the Dragon and the Dog ([CardFace] after the ace: the
/// Dragon, the Phoenix, the Dog).
const int _dragon = _ace + 1;
const int _dog = _ace + 3;

/// The Phoenix played as each value 0..14.
final List<Card> _phoenixAs = [
  for (var v = 0; v <= _ace; v++) Card.phoenix(v.toDouble()),
];

/// A hand as bit masks of its values (bit v for value v, the Mah Jong 1
/// up to the ace 14), and per rank the colours of its cards in the order of
/// the hand: the combinations of the hand without lists of cards.
///
/// [load] it with a hand (a set of cards of the deck: a repeated card counts
/// once, a card the deck does not have not at all, the Phoenix's value is
/// ignored), then add its plays to a list or ask whether it holds a play. The plays are built from one table of the deck's cards (equal to
/// the hand's) and of the Phoenix at each value.
///
/// Each library keeps its own (it is scratch: a call loads it and is done
/// with it before it returns).
class HandMasks {
  /// The bound of a lead: every play is above it.
  static const double anything = double.negativeInfinity;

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

  /// The places (in the order of the hand) of a rank's cards a single, pair
  /// or triplet takes ([_choose]), and of its straight-flush cards.
  final Int8List _pick = Int8List(_suits);
  final Int8List _flush = Int8List(_suits);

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
        if (!_phoenix) _combinable++;
        _phoenix = true;
        continue;
      }
      final n = _count[face];
      if (face >= _two && face <= _ace) {
        final color = card.color.index;
        final bit = 1 << face;
        // Not a card of the deck, or one already counted.
        if (color >= _suits || _suitMask[color] & bit != 0) continue;
        if (n == 0) _faceOrder[_faces++] = face;
        _count[face] = n + 1;
        _colors[face] |= color << (2 * n);
        _combinable++;
        _four |= _tripled & bit;
        _tripled |= _paired & bit;
        _paired |= _held & bit;
        _held |= bit;
        _suitMask[color] |= bit;
      } else if (face != CardFace.none.index && n == 0) {
        _faceOrder[_faces++] = face;
        _count[face] = 1;
        if (face == _mahJong) _held |= 1 << _mahJong;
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

  /// The cards of a single, pair or triplet of the rank of face index [v]
  /// in [_pick]; returns their number. With [everySuit] all of them (in the
  /// order of the hand). Else [k] of them: those outside every
  /// straight-flush bomb first (in the order of the hand); when the play
  /// must take cards of a straight flush, the choice that keeps the most
  /// straight-flush cards (the first such in the order of the hand).
  int _choose(int v, int k, {required bool everySuit}) {
    final n = _count[v];
    if (everySuit || n <= k || v < _two || v > _ace) {
      for (var i = 0; i < n; i++) {
        _pick[i] = i;
      }
      return n;
    }
    var picked = 0;
    var flushCards = 0;
    for (var i = 0; i < n; i++) {
      final color = _colorAt(v, i);
      if (_flushMask(_suitMask[color]) & (1 << v) == 0) {
        if (picked < k) _pick[picked++] = i;
      } else {
        _flush[flushCards++] = i;
      }
    }
    if (picked == k) return k;
    final needed = k - picked;
    // Subsets of the straight-flush cards of [needed], in order, by bits
    // over [_flush].
    var best = 0;
    var bestKept = -1;
    for (var subset = 0; subset < 1 << flushCards; subset++) {
      if (_bitCount(subset) != needed) continue;
      var kept = 0;
      for (var color = 0; color < _suits; color++) {
        var m = _suitMask[color];
        for (var j = 0; j < flushCards; j++) {
          if (subset & (1 << j) != 0 && _colorAt(v, _flush[j]) == color) {
            m &= ~(1 << v);
          }
        }
        kept += _bitCount(_flushMask(m));
      }
      if (kept > bestKept || (kept == bestKept && _before(subset, best))) {
        best = subset;
        bestKept = kept;
      }
    }
    for (var j = 0; j < flushCards; j++) {
      if (best & (1 << j) != 0) _pick[picked++] = _flush[j];
    }
    return k;
  }

  /// Whether the subset [a] of [_flush] comes before [b] in the order of
  /// the hand (lexicographic by their cards' places).
  static bool _before(int a, int b) {
    for (var j = 0; j < 4; j++) {
      final inA = a & (1 << j) != 0;
      final inB = b & (1 << j) != 0;
      if (inA != inB) return inA;
    }
    return false;
  }

  static int _bitCount(int m) {
    var count = 0;
    for (var x = m; x != 0; x &= x - 1) {
      count++;
    }
    return count;
  }

  /// The values of [m] in a run of at least five.
  static int _flushMask(int m) {
    final starts = m & (m >> 1) & (m >> 2) & (m >> 3) & (m >> 4);
    return starts |
        (starts << 1) |
        (starts << 2) |
        (starts << 3) |
        (starts << 4);
  }

  int _colorAt(int v, int i) => (_colors[v] >> (2 * i)) & 3;

  /// The [i]th card of face index [v] in the order of the hand.
  Card _faceCard(int v, int i) => switch (v) {
    _mahJong => _mahJongCard,
    _dragon => _dragonCard,
    _dog => _dogCard,
    _ => _inHand(v, i),
  };

  /// Singles of each face in the order of the hand (each rank one card,
  /// see [_choose]), then the Phoenix.
  void singles(
    List<TichuTurn> out,
    TichuTurn? table, {
    required bool everySuit,
  }) {
    final above = table?.value ?? anything;
    for (var g = 0; g < _faces; g++) {
      final v = _faceOrder[g];
      final n = _choose(v, 1, everySuit: everySuit);
      for (var i = 0; i < n; i++) {
        final card = _faceCard(v, _pick[i]);
        if (card.value > above) out.add(_singleOf(v, card));
      }
    }
    if (!_phoenix) return;
    if (table == null) {
      out.add(_phoenixLead);
    } else if (table.cards.isNotEmpty &&
        table.cards.first.face != CardFace.dragon) {
      out.add(TichuTurn(TurnType.single, [Card.phoenix(table.value + 0.5)]));
    }
  }

  /// Pairs of each rank in the order of the hand ([_choose]): two of its
  /// cards, then a card with the Phoenix.
  void pairs(List<TichuTurn> out, double above, {required bool everySuit}) {
    for (var g = 0; g < _faces; g++) {
      final v = _faceOrder[g];
      if (v < _two || v > _ace || v <= above) continue;
      final n = _choose(v, 2, everySuit: everySuit);
      for (var i = 0; i < n - 1; i++) {
        for (var j = i + 1; j < n; j++) {
          out.add(_pairOf(v, _colorAt(v, _pick[i]), _colorAt(v, _pick[j])));
        }
      }
      if (!_phoenix) continue;
      final m = _choose(v, 1, everySuit: everySuit);
      for (var i = 0; i < m; i++) {
        out.add(_pairOf(v, _colorAt(v, _pick[i]), _suits));
      }
    }
  }

  /// Triplets of each rank in the order of the hand ([_choose]): three of
  /// its cards, then two with the Phoenix.
  void triplets(List<TichuTurn> out, double above, {required bool everySuit}) {
    for (var g = 0; g < _faces; g++) {
      final v = _faceOrder[g];
      if (_count[v] < 2 || v < _two || v > _ace || v <= above) continue;
      final n = _choose(v, 3, everySuit: everySuit);
      for (var i = 0; i < n - 2; i++) {
        for (var j = i + 1; j < n - 1; j++) {
          for (var k = j + 1; k < n; k++) {
            out.add(
              _tripletOf(
                v,
                _colorAt(v, _pick[i]),
                _colorAt(v, _pick[j]),
                _colorAt(v, _pick[k]),
              ),
            );
          }
        }
      }
      if (!_phoenix) continue;
      final m = _choose(v, 2, everySuit: everySuit);
      for (var i = 0; i < m - 1; i++) {
        for (var j = i + 1; j < m; j++) {
          out.add(
            _tripletOf(v, _colorAt(v, _pick[i]), _colorAt(v, _pick[j]), _suits),
          );
        }
      }
    }
  }

  /// Straights of [minLength] to [maxLength] cards, by length, above
  /// [above]: one per list of ranks (each rank its highest-coloured card),
  /// the Phoenix filling a rank above, below or inside a run of at least
  /// four. With [breakSuits], a straight in one suit (a bomb) breaks the
  /// suit with another card of the same rank, the lowest such rank, or is
  /// left out.
  void straights(
    List<TichuTurn> out,
    int minLength,
    int maxLength,
    double above, {
    bool breakSuits = true,
  }) {
    final longest = _straightCandidates();
    final last = maxLength < longest ? maxLength : longest;
    for (var length = minLength < 5 ? 5 : minLength; length <= last; length++) {
      var seen = 0;
      for (var c = 0; c < _candidates; c++) {
        for (var o = 0; o <= _candLength[c] - length; o++) {
          final top = _candTop[c] - o;
          final bottom = top - length + 1;
          final phoenix = _phoenixIn(c, top, bottom);
          final key = top * 16 + phoenix;
          if (_contains(seen, key)) continue;
          _seen[seen++] = key;
          if (top <= above) continue;
          final cards = List<Card>.filled(length, _mahJongCard);
          for (var i = 0; i < length; i++) {
            final v = top - i;
            cards[i] = v == phoenix ? _phoenixAs[v] : _top(v);
          }
          if (!breakSuits ||
              phoenix != 0 ||
              bottom == _mahJong ||
              !_inOneSuit(cards)) {
            out.add(TichuTurn(TurnType.straight, cards));
          }
        }
      }
    }
  }

  /// Whether the hand holds a straight of [length] cards above [above] with
  /// its card of value [v].
  bool hasStraightWith(int length, double above, int v) {
    if (length < 5) return false;
    _straightCandidates();
    for (var c = 0; c < _candidates; c++) {
      for (var o = 0; o <= _candLength[c] - length; o++) {
        final top = _candTop[c] - o;
        final bottom = top - length + 1;
        if (top > above &&
            v >= bottom &&
            v <= top &&
            v != _phoenixIn(c, top, bottom)) {
          return true;
        }
      }
    }
    return false;
  }

  /// The Phoenix's value in the straight of candidate [c] from [top] down to
  /// [bottom], 0 when it is not in it.
  int _phoenixIn(int c, int top, int bottom) {
    final p = _candPhoenix[c];
    return p >= bottom && p <= top ? p : 0;
  }

  /// The straights to cut every straight from: the runs of at least five
  /// ranks, and with the Phoenix each run of at least four extended above
  /// and below, and two runs joined over a gap of one rank. Returns the
  /// longest.
  int _straightCandidates() {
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
    return _longestCandidate();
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
    final longest = 2 * _pairStraightCandidates();
    final last = maxLength < longest ? maxLength : longest;
    for (
      var length = minLength < 4 ? 4 : minLength;
      length <= last;
      length += 2
    ) {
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

  /// Whether the hand holds a pair straight of [length] cards above [above]
  /// with a card of value [v].
  bool hasPairStraightWith(int length, double above, int v) {
    if (length.isOdd || length < 4) return false;
    _pairStraightCandidates();
    final pairs = length ~/ 2;
    for (var c = 0; c < _candidates; c++) {
      for (var o = 0; o <= _candLength[c] - pairs; o++) {
        final top = _candTop[c] - o;
        if (top > above && v <= top && v > top - pairs) return true;
      }
    }
    return false;
  }

  /// The pair straights to cut every pair straight from: the runs of at
  /// least two pairs, and with the Phoenix two runs joined by a single card
  /// between them, and each run extended by a single card above and below.
  /// Returns the most pairs.
  int _pairStraightCandidates() {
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
    return _longestCandidate();
  }

  /// Full houses above [above]: a triple (its three highest-coloured
  /// cards) with another triple's or a pair's two highest-coloured cards;
  /// with the Phoenix also a pair promoted to a triple with another pair,
  /// and a triple with a single and the Phoenix. With [higherReadingsOnly]
  /// each set of cards once: of two pairs and the Phoenix only the higher
  /// triple, which beats everything the lower one does.
  void fullHouses(
    List<TichuTurn> out,
    double above, {
    bool higherReadingsOnly = true,
  }) {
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
      final others = higherReadingsOnly ? (1 << t) - 1 : ~(1 << t);
      _fullHouses(out, t, 2, pairsOnly & others);
      _fullHouses(out, t, 2, _tripled & others);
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

  /// Whether the hand holds a full house above [above] (either reading of
  /// two pairs and the Phoenix) with a card of value [v].
  bool hasFullHouseWith(double above, int v) {
    if (_combinable < 5) return false;
    final bit = 1 << v;
    final pairsOnly = _paired & ~_tripled;
    // A triple above with another triple or a pair, one of them [v].
    for (var t = _ace; t >= _two && t > above; t--) {
      if (_tripled & (1 << t) == 0) continue;
      final partners = (_tripled & ~(1 << t)) | pairsOnly;
      if (t == v ? partners != 0 : partners & bit != 0) return true;
      if (_phoenix && (t == v ? _single != 0 : _single & bit != 0)) {
        return true;
      }
    }
    if (!_phoenix) return false;
    // A pair promoted above with another pair or a triple.
    for (var t = _ace; t >= _two && t > above; t--) {
      if (pairsOnly & (1 << t) == 0) continue;
      final partners = (pairsOnly & ~(1 << t)) | _tripled;
      if (t == v ? partners != 0 : partners & bit != 0) return true;
    }
    return false;
  }

  /// Whether the hand holds a bomb.
  bool get hasBomb => _four != 0 || _suitRun;

  /// The number of cards of [face] in the hand.
  int count(CardFace face) =>
      face == CardFace.phoenix ? (_phoenix ? 1 : 0) : _count[face.index];

  /// Whether the hand holds the Phoenix.
  bool get hasPhoenix => _phoenix;

  /// The value of the highest bomb with a card of value [v], or
  /// [anything] when no bomb holds one.
  double highestBombWith(int v) {
    var best = anything;
    if (!hasBomb || v < _two || v > _ace) return best;
    if (_four & (1 << v) != 0) best = v.toDouble();
    if (!_suitRun) return best;
    for (var color = 0; color < _suits; color++) {
      if (!_holds(v, color)) continue;
      final m = _suitMask[color];
      var top = v;
      while (top < _ace && m & (1 << (top + 1)) != 0) {
        top++;
      }
      var bottom = v;
      while (bottom > _two && m & (1 << (bottom - 1)) != 0) {
        bottom--;
      }
      final length = top - bottom + 1;
      if (length < 5) continue;
      final value = TichuTurn.bombValue(length, top.toDouble());
      if (value > best) best = value;
    }
    return best;
  }

  /// Bombs above [above]: four of a kind in the order of the hand, then per colour each maximal run of
  /// at least five, highest first.
  void bombs(List<TichuTurn> out, double above) {
    if (_four == 0 && !_suitRun) return;
    for (var g = 0; g < _faces; g++) {
      final v = _faceOrder[g];
      if (_four & (1 << v) == 0 || v <= above) continue;
      out.add(
        TichuTurn(TurnType.bomb, [
          for (var color = _suits - 1; color >= 0; color--) _card(v, color),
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
            for (var i = 0; i < length; i++) _card(top - i, color),
          ]),
        );
      }
    }
  }
}
