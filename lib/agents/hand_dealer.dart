import 'dart:math';
import 'dart:typed_data';

import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/matched_dealer.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/agents/nn/belief_transformer.dart';
import 'package:tichu/agents/nn/linear.dart';
import 'package:tichu/agents/nn/safetensors.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// Deals whole hands from the belief net's tokens, card by card from the
/// specials and Aces down (`rl/value/hand_head.py`): each card's odds are the
/// net's, shifted by what the hands already hold (a hidden state that adds one
/// vector per dealt card, and the pairs, runs and high cards around the card)
/// and by the room left. The net runs once a decision, and so does everything
/// here that reads its tokens; a card costs a few hundred additions.
class HandHead {
  /// What a hand holds around a card, one of each group: of its rank (0-3),
  /// ranks in a row above it (0-4), the same in its suit, high cards (0-6).
  static const int _near = 4 + 5 + 5 + 7;
  static const int _mixed = 32;

  /// The order of the deal: Dragon, Phoenix, Dog, Mahjong, then rank by rank.
  static final List<int> _order = [
    55,
    54,
    53,
    52,
    for (var rank = 12; rank >= 0; rank--)
      for (var suit = 0; suit < 4; suit++) suit * 13 + rank,
  ];

  /// Size of the hidden state.
  final int _hidden;
  final Float64List _room;

  /// The state before the first card, of the state token and the room.
  final Linear _start;
  final Float64List _startRoom;

  /// What a dealt card (slot x holder) adds to the state.
  final Float64List _dealt;

  /// Per slot x holder: what it reads off the state and off [_near]; the
  /// card tokens add theirs.
  final Float64List _read;
  final Linear _tokenRead;
  final Float64List _nearRead;
  final Linear _tokenNear;

  /// A small layer over the card, the state and [_near] together.
  final Linear _mixCard;
  final Linear _mixState;
  final Float64List _mixNear;
  final Float64List _out;

  HandHead._(
    this._hidden,
    this._room,
    this._start,
    this._startRoom,
    this._dealt,
    this._read,
    this._tokenRead,
    this._nearRead,
    this._tokenNear,
    this._mixCard,
    this._mixState,
    this._mixNear,
    this._out,
  );

  /// The head in the belief net's [file]; null when it has none.
  static HandHead? read(Safetensors file) {
    final hidden = file.metadata['hands_hidden'];
    if (hidden == null) return null;
    final h = int.parse(hidden);
    final dim = int.parse(file.meta('dim'));
    const slots = CardKnowledge.slotCount;
    Float64List tensor(String name, List<int> shape) =>
        file.tensor('hands.$name', shape);
    Linear linear(String name, int inputs, int outputs) => Linear(
      tensor('$name.weight', [outputs, inputs]),
      tensor('$name.bias', [outputs]),
      inputs,
    );
    return HandHead._(
      h,
      tensor('room', [3]),
      linear('start', dim, h),
      tensor('start_room', [3, h]),
      tensor('dealt', [slots, 3, h]),
      tensor('read', [slots, 3, h]),
      linear('token_read', dim, 12 * h),
      tensor('near_read', [slots, 3, _near]),
      linear('token_near', dim, 3 * _near),
      linear('mix_card', dim, 4 * _mixed),
      linear('mix_state', h, 3 * _mixed),
      tensor('mix_near', [_near, _mixed]),
      tensor('out', [_mixed]),
    );
  }

  /// Minus the log of the chance of the deal [holders] (card slot -> 0..2,
  /// -1 not hidden), but for the [known] cards (-1: not known): how the head
  /// is scored in training.
  double nats(BeliefTokens belief, List<int> holders, List<int> known) {
    final room = Int32List(3);
    for (final holder in holders) {
      if (holder >= 0) room[holder]++;
    }
    var nats = 0.0;
    HandDealer._(
      this,
      belief,
      [
        for (final slot in _order)
          if (holders[slot] >= 0) slot,
      ],
      Int8List.fromList(known),
      room,
    )._walk((slot, odds) {
      final holder = holders[slot];
      nats -= log(odds[holder]);
      return holder;
    });
    return nats;
  }

  /// The dealer of [unseen]'s cards.
  HandDealer dealer(BeliefTokens belief, UnseenCards unseen) {
    final cards = List<Card?>.filled(CardKnowledge.slotCount, null);
    final pinned = Int8List(CardKnowledge.slotCount);
    pinned.fillRange(0, pinned.length, -1);
    final room = Int32List(3);
    for (final seat in unseen.others) {
      final k = unseen.relative(seat);
      room[k] = unseen.room[seat];
      for (final card in unseen.known[seat]) {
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
        for (final slot in _order)
          if (cards[slot] != null) slot,
      ],
      pinned,
      room,
      cardsOf: (cards: cards, unseen: unseen),
    );
  }
}

/// [HandHead] at one decision.
class HandDealer implements WorldDealer {
  final HandHead _head;
  final List<int> _slots;
  final Int8List _pinned;
  final Int32List _room;

  /// The cards by slot and whose they may be; null when only [HandHead.nats]
  /// walks the slots.
  final ({List<Card?> cards, UnseenCards unseen})? cardsOf;

  final Float64List _start;

  /// Per card of [_slots] and holder: its logit less the demand expected for
  /// the room, its weights for the state and for the hands around it.
  final Float64List _base;
  final Float64List _read;
  final Float64List _near;

  /// Per card of [_slots], its part of the small layer.
  final Float64List _mix;

  HandDealer._(
    this._head,
    BeliefTokens belief,
    this._slots,
    this._pinned,
    this._room, {
    this.cardsOf,
  }) : _start = Float64List(_head._hidden),
       _base = Float64List(_slots.length * 3),
       _read = Float64List(_slots.length * 3 * _head._hidden),
       _near = Float64List(_slots.length * 3 * HandHead._near),
       _mix = Float64List(_slots.length * HandHead._mixed) {
    final h = _head._hidden;
    const near = HandHead._near;
    const mixed = HandHead._mixed;
    _head._start.apply(belief.tokens[0], _start);
    for (var k = 0; k < 3; k++) {
      for (var d = 0; d < h; d++) {
        _start[d] += _head._startRoom[k * h + d] * _room[k];
      }
    }
    final due = Float64List(3);
    final tokenRead = Float64List(12 * h);
    final tokenNear = Float64List(3 * near);
    final tokenMix = Float64List(4 * mixed);
    var last = -1;
    for (var i = _slots.length - 1; i >= 0; i--) {
      final slot = _slots[i];
      final token = 1 + (slot >= 52 ? 13 : slot % 13);
      if (token != last) {
        last = token;
        _head._tokenRead.apply(belief.tokens[token], tokenRead);
        _head._tokenNear.apply(belief.tokens[token], tokenNear);
        _head._mixCard.apply(belief.tokens[token], tokenMix);
      }
      final card = slot >= 52 ? slot - 52 : slot ~/ 13;
      // This layer counts the special cards in the order of the deal.
      final mixCard = slot >= 52 ? 3 - card : card;
      _mix.setRange(i * mixed, (i + 1) * mixed, tokenMix, mixCard * mixed);
      final top = max(
        belief.logits[slot * 3],
        max(belief.logits[slot * 3 + 1], belief.logits[slot * 3 + 2]),
      );
      var total = 0.0;
      for (var k = 0; k < 3; k++) {
        total += exp(belief.logits[slot * 3 + k] - top);
      }
      for (var k = 0; k < 3; k++) {
        final logit = belief.logits[slot * 3 + k];
        due[k] += _pinned[slot] < 0
            ? exp(logit - top) / total
            : (_pinned[slot] == k ? 1 : 0);
        _base[i * 3 + k] = logit - _head._room[k] * log(max(due[k], 1e-3));
        for (var d = 0; d < h; d++) {
          _read[(i * 3 + k) * h + d] =
              _head._read[(slot * 3 + k) * h + d] +
              tokenRead[(card * 3 + k) * h + d];
        }
        for (var f = 0; f < near; f++) {
          _near[(i * 3 + k) * near + f] =
              _head._nearRead[(slot * 3 + k) * near + f] +
              tokenNear[k * near + f];
        }
      }
    }
  }

  /// The logarithms of the room a hand can have.
  static final Float64List _logs = Float64List.fromList([
    for (var n = 0; n <= 14; n++) log(n),
  ]);

  // Scratch of [_walk], a dealer deals dozens of worlds.
  late final Float64List _state = Float64List(_head._hidden);
  late final Float64List _open = Float64List(_head._hidden);
  final Float64List _mixState = Float64List(3 * HandHead._mixed);
  final Float64List _odds = Float64List(3);
  final Int32List _left = Int32List(3);
  final Int32List _kept = Int32List(3);
  final Int32List _ranks = Int32List(3);
  final Int32List _suits = Int32List(12);
  final Int32List _high = Int32List(3);
  final Int32List _same = Int32List(3);
  late final Int8List _holders = Int8List(_pinned.length);

  /// Goes through the deal: [choose] gives each free card's holder from its
  /// odds (they add up to 1; 0 without room).
  void _walk(int Function(int slot, Float64List odds) choose) {
    final h = _head._hidden;
    const mixed = HandHead._mixed;
    // Read once: the loops below run for every card, holder and number.
    final roomWeight = _head._room;
    final dealtAdds = _head._dealt;
    final mixNear = _head._mixNear;
    final out = _head._out;
    final base = _base;
    final reads = _read;
    final nears = _near;
    final mix = _mix;
    final state = _state..setAll(0, _start);
    final open = _open;
    final mixState = _mixState;
    final odds = _odds;
    final left = _left..setAll(0, _room);
    // Room kept for the pinned cards still to come.
    final kept = _kept..fillRange(0, 3, 0);
    for (final slot in _slots) {
      if (_pinned[slot] >= 0) kept[_pinned[slot]]++;
    }
    // Each hand's ranks and, per suit, ranks as bits; its high cards.
    final ranks = _ranks..fillRange(0, 3, 0);
    final suits = _suits..fillRange(0, 12, 0);
    final high = _high..fillRange(0, 3, 0);
    final same = _same;
    var rankNow = -1;
    for (var i = 0; i < _slots.length; i++) {
      final slot = _slots[i];
      final special = slot >= 52;
      final rank = special ? -1 : slot % 13;
      final suit = special ? 0 : slot ~/ 13;
      if (rank != rankNow) {
        rankNow = rank;
        same.fillRange(0, 3, 0);
      }
      var holder = _pinned[slot];
      if (holder < 0) {
        for (var d = 0; d < h; d++) {
          open[d] = state[d] > 0 ? state[d] : 0;
        }
        _head._mixState.apply(open, mixState);
        var top = double.negativeInfinity;
        for (var k = 0; k < 3; k++) {
          if (left[k] <= kept[k]) continue;
          var x = base[i * 3 + k] + roomWeight[k] * _logs[left[k]];
          final read = (i * 3 + k) * h;
          for (var d = 0; d < h; d++) {
            x += open[d] * reads[read + d];
          }
          // The one feature of each group; a special card has only the last.
          final f3 = 14 + high[k];
          final near = (i * 3 + k) * HandHead._near;
          x += nears[near + f3];
          var f0 = f3;
          var f1 = f3;
          var f2 = f3;
          if (!special) {
            f0 = same[k];
            f1 = 4 + _run(ranks[k], rank);
            f2 = 9 + _run(suits[k * 4 + suit], rank);
            x += nears[near + f0] + nears[near + f1] + nears[near + f2];
          }
          for (var d = 0; d < mixed; d++) {
            var y =
                mix[i * mixed + d] +
                mixState[k * mixed + d] +
                mixNear[f3 * mixed + d];
            if (!special) {
              y +=
                  mixNear[f0 * mixed + d] +
                  mixNear[f1 * mixed + d] +
                  mixNear[f2 * mixed + d];
            }
            if (y > 0) x += y * out[d];
          }
          odds[k] = x;
          if (x > top) top = x;
        }
        var total = 0.0;
        for (var k = 0; k < 3; k++) {
          odds[k] = left[k] <= kept[k] ? 0 : exp(odds[k] - top);
          total += odds[k];
        }
        for (var k = 0; k < 3; k++) {
          odds[k] = roundOdds(odds[k] / total);
        }
        holder = choose(slot, odds);
      } else {
        kept[holder]--;
      }
      left[holder]--;
      final dealt = (slot * 3 + holder) * h;
      for (var d = 0; d < h; d++) {
        state[d] += dealtAdds[dealt + d];
      }
      if (special) {
        if (slot >= 54) high[holder]++;
      } else {
        same[holder]++;
        ranks[holder] |= 1 << rank;
        suits[holder * 4 + suit] |= 1 << rank;
        if (rank == 12) high[holder]++;
      }
    }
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
    final holders = _holders..setAll(0, _pinned);
    _walk((slot, odds) {
      var x = random.nextDouble();
      var holder = -1;
      for (var k = 0; k < 3; k++) {
        if (odds[k] <= 0 || (holder >= 0 && x <= 0)) continue;
        holder = k;
        x -= odds[k];
      }
      return holders[slot] = holder;
    });
    final (:cards, :unseen) = cardsOf!;
    final hands = [for (var k = 0; k < 3; k++) <Card>[]];
    for (final slot in _slots) {
      hands[holders[slot]].add(cards[slot]!);
    }
    return [
      for (var s = 0; s < 4; s++)
        if (s == unseen.seat)
          unseen.known[s]
        else
          Hand(hands[unseen.relative(s)]),
    ];
  }
}
