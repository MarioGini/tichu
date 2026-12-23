import 'dart:math';
import 'dart:typed_data';

import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/matched_dealer.dart';
import 'package:tichu/agents/nn/linear.dart';
import 'package:tichu/agents/nn/safetensors.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// What the belief net knows about one decision, for [HandHead.dealer].
class BeliefTokens {
  /// The normed state token and 14 card tokens (13 ranks, specials).
  final List<Float64List> tokens;

  /// Holder logits, card slot x 3.
  final List<double> logits;

  const BeliefTokens(this.tokens, this.logits);
}

/// Deals whole hands from the belief net's tokens, card by card from the
/// specials and Aces down: each card's odds are the net's, shifted by what
/// the hands already hold (a hidden state that adds one vector per dealt
/// card, and the pairs, runs and high cards around the card) and by the room
/// left. The net runs once; a card costs a few hundred additions.
class HandHead {
  static const int _dim = 128;
  static const int _near = 21;
  static const int _card = 24;
  static const int _hand = 16;
  static const int _mixed = 32;

  /// The order of the deal: Dragon, Phoenix, Dog, Mahjong, then rank by rank.
  static final List<int> order = [
    55,
    54,
    53,
    52,
    for (var rank = 12; rank >= 0; rank--)
      for (var suit = 0; suit < 4; suit++) suit * 13 + rank,
  ];

  final int _hidden;
  final Float64List _room;
  final Float64List _startWeight;
  final Float64List _startBias;
  final Float64List _dealt;
  final Float64List _left;
  final Float64List _read;
  final Float64List _tokenWeight;
  final Float64List _tokenBias;
  final Float64List _nearRead;
  final Float64List _nearWeight;
  final Float64List _nearBias;

  /// The joint reading (card, holder, hands around it) of each step.
  final Linear _cardOf;
  final Linear _hands;
  final Linear _mix;
  final Linear _out;

  HandHead._(
    this._hidden,
    this._room,
    this._startWeight,
    this._startBias,
    this._dealt,
    this._left,
    this._read,
    this._tokenWeight,
    this._tokenBias,
    this._nearRead,
    this._nearWeight,
    this._nearBias,
    this._cardOf,
    this._hands,
    this._mix,
    this._out,
  );

  factory HandHead.fromSafetensorsBytes(Uint8List bytes) {
    final file = Safetensors.parse(bytes);
    final h = int.parse(file.meta('hidden'));
    Linear linear(String name, int inputs, int outputs) => Linear(
      file.tensor('$name.weight', [outputs, inputs]),
      file.tensor('$name.bias', [outputs]),
      inputs,
    );
    return HandHead._(
      h,
      file.tensor('room', [3]),
      file.tensor('start.weight', [h, _dim]),
      file.tensor('start.bias', [h]),
      file.tensor('dealt', [CardKnowledge.slotCount, 3, h]),
      file.tensor('left.weight', [h, 3]),
      file.tensor('read', [CardKnowledge.slotCount, 3, h]),
      file.tensor('token.weight', [12 * h, _dim]),
      file.tensor('token.bias', [12 * h]),
      file.tensor('nw', [CardKnowledge.slotCount, 3, _near]),
      file.tensor('nt.weight', [3 * _near, _dim]),
      file.tensor('nt.bias', [3 * _near]),
      linear('pt', _dim, 4 * _card),
      linear('ph', h, 3 * _hand),
      linear('mix.0', _card + _hand + _near, _mixed),
      linear('mix.2', _mixed, 1),
    );
  }

  /// `weight[row] . x + bias[row]`.
  static double _dot(
    Float64List weight,
    Float64List bias,
    int row,
    Float64List x,
  ) {
    var sum = bias[row];
    final at = row * x.length;
    for (var i = 0; i < x.length; i++) {
      sum += weight[at + i] * x[i];
    }
    return sum;
  }

  /// Nats of the deal [holders] (card slot -> 0..2, -1 not hidden).
  double nats(BeliefTokens belief, List<int> holders) {
    final slots = [
      for (final slot in order)
        if (holders[slot] >= 0) slot,
    ];
    final room = Int32List(3);
    for (final slot in slots) {
      room[holders[slot]]++;
    }
    return HandDealer._(
      this,
      belief,
      slots,
      Int8List(CardKnowledge.slotCount)
        ..fillRange(0, CardKnowledge.slotCount, -1),
      room,
      const [],
      const [],
    ).score([for (final slot in slots) holders[slot]]);
  }

  /// The dealer of [unseen]'s cards.
  HandDealer dealer(BeliefTokens belief, UnseenCards unseen) {
    final cards = List<Card?>.filled(CardKnowledge.slotCount, null);
    final pinned = Int8List(CardKnowledge.slotCount);
    pinned.fillRange(0, pinned.length, -1);
    final ids = List<String?>.filled(3, null);
    final room = Int32List(3);
    unseen.relative.forEach((id, k) => ids[k] = id);
    for (final id in unseen.others) {
      final k = unseen.relative[id]!;
      room[k] = unseen.room[id]!;
      for (final card in unseen.pinned[id] ?? const <Card>[]) {
        cards[cardSlot(card)] = card;
        pinned[cardSlot(card)] = k;
        room[k]++;
      }
    }
    for (final card in unseen.pool) {
      cards[cardSlot(card)] = card;
    }
    return HandDealer._(
      this,
      belief,
      [
        for (final slot in order)
          if (cards[slot] != null) slot,
      ],
      pinned,
      room,
      cards,
      ids,
    );
  }
}

/// [HandHead] at one decision.
class HandDealer implements WorldDealer {
  final HandHead _head;
  final List<int> _slots;
  final Int8List _pinned;
  final Int32List _room;
  final List<Card?> _cards;
  final List<String?> _ids;

  late final Float64List _start;

  /// Per card of [_slots] and holder: its logit with the room's expected
  /// demand taken off, what it reads off the hidden state, and its weights
  /// for the hands around it.
  late final Float64List _base;
  late final Float64List _read;
  late final Float64List _near;

  late final List<Float64List> _cardTokens;
  final Float64List _open;
  final Float64List _handsNow = Float64List(3 * HandHead._hand);
  final Float64List _x = Float64List(
    HandHead._card + HandHead._hand + HandHead._near,
  );
  final Float64List _y = Float64List(HandHead._mixed);
  final Float64List _z = Float64List(1);

  final Float64List _state;
  final Int32List _left = Int32List(3);
  final Int32List _kept = Int32List(3);
  final Int32List _ranks = Int32List(3);
  final Int32List _suits = Int32List(12);
  final Int32List _same = Int32List(3);
  final Int32List _high = Int32List(3);
  final Float64List _p = Float64List(3);

  HandDealer._(
    this._head,
    BeliefTokens belief,
    this._slots,
    this._pinned,
    this._room,
    this._cards,
    this._ids,
  ) : _state = Float64List(_head._hidden),
      _open = Float64List(_head._hidden) {
    final h = _head._hidden;
    final tokens = belief.tokens;
    _cardTokens = [
      for (var t = 1; t < tokens.length; t++) Float64List(4 * HandHead._card),
    ];
    for (var t = 1; t < tokens.length; t++) {
      _head._cardOf.apply(tokens[t], _cardTokens[t - 1]);
    }
    _start = Float64List.fromList([
      for (var i = 0; i < h; i++)
        HandHead._dot(_head._startWeight, _head._startBias, i, tokens[0]) +
            [for (var k = 0; k < 3; k++) _head._left[i * 3 + k] * _room[k]]
                    .reduce((a, b) => a + b) /
                14,
    ]);
    const near = HandHead._near;
    final n = _slots.length;
    _base = Float64List(n * 3);
    _read = Float64List(n * 3 * h);
    _near = Float64List(n * 3 * near);
    final due = Float64List(3);
    for (var i = n - 1; i >= 0; i--) {
      final slot = _slots[i];
      final special = slot >= 52;
      final token = tokens[1 + (special ? 13 : slot % 13)];
      final card = special ? slot - 52 : slot ~/ 13;
      final logits = [for (var k = 0; k < 3; k++) belief.logits[slot * 3 + k]];
      final top = logits.reduce(max);
      final e = [for (final x in logits) exp(x - top)];
      final z = e[0] + e[1] + e[2];
      for (var k = 0; k < 3; k++) {
        due[k] += e[k] / z;
        _base[i * 3 + k] = logits[k] - _head._room[k] * log(max(due[k], 1e-3));
        for (var d = 0; d < h; d++) {
          _read[(i * 3 + k) * h + d] =
              _head._read[(slot * 3 + k) * h + d] +
              HandHead._dot(
                _head._tokenWeight,
                _head._tokenBias,
                (card * 3 + k) * h + d,
                token,
              );
        }
        for (var f = 0; f < near; f++) {
          _near[(i * 3 + k) * near + f] =
              _head._nearRead[(slot * 3 + k) * near + f] +
              HandHead._dot(
                _head._nearWeight,
                _head._nearBias,
                k * near + f,
                token,
              );
        }
      }
    }
  }

  /// Deals with [random], or scores [holders], choosing each free card's holder from its odds.
  void _walk(
    void Function(int i, int slot, int holder) dealt,
    Random? random,
    List<int>? holders,
  ) {
    final h = _head._hidden;
    const near = HandHead._near;
    final state = _state..setAll(0, _start);
    final left = _left..setAll(0, _room);
    // Room kept for the pinned cards still to come.
    final kept = _kept..fillRange(0, 3, 0);
    if (holders == null) {
      for (final slot in _slots) {
        if (_pinned[slot] >= 0) kept[_pinned[slot]]++;
      }
    }
    _ranks.fillRange(0, 3, 0);
    _suits.fillRange(0, 12, 0);
    _high.fillRange(0, 3, 0);
    var rankNow = -1;
    for (var i = 0; i < _slots.length; i++) {
      final slot = _slots[i];
      final special = slot >= 52;
      final rank = special ? -1 : slot % 13;
      final suit = special ? 0 : slot ~/ 13;
      if (rank != rankNow) {
        rankNow = rank;
        _same.fillRange(0, 3, 0);
      }
      var holder = _pinned[slot];
      if (holder < 0 || holders != null) {
        var top = double.negativeInfinity;
        for (var d = 0; d < h; d++) {
          _open[d] = state[d] > 0 ? state[d] : 0;
        }
        _head._hands.apply(_open, _handsNow);
        const cardWidth = HandHead._card;
        const handWidth = HandHead._hand;
        final own = _cardTokens[special ? 13 : rank];
        final card = special ? 55 - slot : suit; // in the deal's order
        for (var d = 0; d < cardWidth; d++) {
          _x[d] = own[card * cardWidth + d];
        }
        for (var k = 0; k < 3; k++) {
          if (left[k] - kept[k] <= 0) {
            _p[k] = double.negativeInfinity;
            continue;
          }
          final at = (i * 3 + k) * h;
          var x = _base[i * 3 + k] + _head._room[k] * log(left[k]);
          for (var d = 0; d < h; d++) {
            final s = state[d];
            if (s > 0) x += s * _read[at + d];
          }
          final w = (i * 3 + k) * near;
          const around = cardWidth + handWidth;
          _x.fillRange(around, around + near, 0);
          for (var d = 0; d < handWidth; d++) {
            _x[cardWidth + d] = _handsNow[k * handWidth + d];
          }
          void see(int feature) {
            x += _near[w + feature];
            _x[around + feature] = 1;
          }

          if (!special) {
            see(_same[k]);
            see(4 + _run(_ranks[k], rank));
            see(9 + _run(_suits[k * 4 + suit], rank));
          }
          see(14 + _high[k]);
          _head._mix.apply(_x, _y);
          for (var d = 0; d < _y.length; d++) {
            if (_y[d] < 0) _y[d] = 0;
          }
          _head._out.apply(_y, _z);
          x += _z[0];
          _p[k] = x;
          if (x > top) top = x;
        }
        var total = 0.0;
        for (var k = 0; k < 3; k++) {
          _p[k] = left[k] - kept[k] <= 0 ? 0 : exp(_p[k] - top);
          total += _p[k];
        }
        if (holders != null) {
          holder = holders[i];
          nats -= log(_p[holder] / total);
        } else {
          var x = random!.nextDouble() * total;
          holder = -1;
          for (var k = 0; k < 3; k++) {
            if (_p[k] <= 0 || (holder >= 0 && x <= 0)) continue;
            holder = k;
            x -= _p[k];
          }
        }
      }
      dealt(i, slot, holder);
      if (holders == null && _pinned[slot] >= 0) kept[holder]--;
      left[holder]--;
      final at = (slot * 3 + holder) * h;
      for (var d = 0; d < h; d++) {
        state[d] += _head._dealt[at + d] - _head._left[d * 3 + holder] / 14;
      }
      if (special) {
        if (slot >= 54) _high[holder]++;
      } else {
        _same[holder]++;
        _ranks[holder] |= 1 << rank;
        _suits[holder * 4 + suit] |= 1 << rank;
        if (rank == 12) _high[holder]++;
      }
    }
  }

  /// Nats of the deal last scored by [score].
  double nats = 0;

  /// The nats of the deal [holders] (per card of the order that is hidden).
  double score(List<int> holders) {
    nats = 0;
    _walk((_, _, _) {}, null, holders);
    return nats;
  }

  /// Ranks held in a row right above [rank], at most 4.
  static int _run(int mask, int rank) {
    var n = 0;
    while (n < 4 && mask & (1 << (rank + 1 + n)) != 0) {
      n++;
    }
    return n;
  }

  @override
  Deal deal(Random random) {
    final hands = [for (var k = 0; k < 3; k++) <Card>[]];
    _walk((_, slot, k) => hands[k].add(_cards[slot]!), random, null);
    return {
      for (var k = 0; k < 3; k++)
        if (_ids[k] case final id? when _room[k] > 0) id: hands[k],
    };
  }
}
