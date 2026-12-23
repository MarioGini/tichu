import 'dart:math';
import 'dart:typed_data';

import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// The other players' hands in one re-deal of the unseen cards (a world
/// is the state with these hands).
typedef Deal = Map<String, List<Card>>;

/// Deals the worlds of one decision.
abstract interface class WorldDealer {
  Deal deal(Random random);
}

/// How the endgame search turns the belief net's per-card holder
/// probabilities into worlds (`EndgameSearch.sampler`).
enum WorldSampler {
  /// Card by card in random order, each to a player in proportion to the
  /// belief times the room left in their hand. Not the distribution the
  /// belief describes: a card's frequency in a hand drifts from its
  /// probability, most for the high-probability cards of small hands
  /// (`rl/README.md`, "Belief net").
  sequential,

  /// [MatchedDealer]: each card lands with each player as often as the
  /// belief says (after fitting the belief to the hand sizes).
  matched,

  /// [matched], then rejection by the belief net's structure heads
  /// ([StructureFilter]): who holds a bomb and how many high cards. Plain
  /// [matched] with a net without the heads.
  structured,

  /// Whole hands, each card given the ones dealt before it (`HandDealer`).
  hands,
}

/// What an actor cannot see in a state: the other players who hold
/// cards, the cards known to be in their hands (the actor's schupf passes
/// the receiver still holds), and the pool of the rest.
class UnseenCards {
  /// Players other than the actor that hold cards, in seat order.
  final List<String> others;

  /// 0 left opponent, 1 partner, 2 right opponent (the belief's columns).
  final Map<String, int> relative;

  /// Cards known to be in a hand: the actor passed them in the schupf and
  /// the receiver has not played them.
  final Map<String, List<Card>> pinned;

  /// The cards to deal: canonical order (by [cardSlot]) when asked for.
  final List<Card> pool;

  /// Pool cards each player gets: hand size minus pinned cards.
  final Map<String, int> room;

  const UnseenCards._(
    this.others,
    this.relative,
    this.pinned,
    this.pool,
    this.room,
  );

  factory UnseenCards.of(GameEngineState state, String actorId) {
    final actor = state.players.firstWhere((p) => p.id == actorId);
    String idAt(int offset) =>
        state.players.firstWhere((p) => p.seat == (actor.seat + offset) % 4).id;
    final pass = state.completedSchupfSelections[actorId];
    final pinned = <String, List<Card>>{};
    if (pass != null) {
      for (final (offset, card) in [
        (1, pass.toLeft),
        (2, pass.toPartner),
        (3, pass.toRight),
      ]) {
        final id = idAt(offset);
        final hand = state.hands[id] ?? const <Card>[];
        final i = hand.indexWhere(
          (c) => c.face == card.face && c.color == card.color,
        );
        if (i >= 0) (pinned[id] ??= []).add(hand[i]);
      }
    }
    final others = [
      for (final p in state.players)
        if (p.id != actorId && (state.hands[p.id]?.isNotEmpty ?? false)) p.id,
    ];
    final pool = <Card>[];
    for (final id in others) {
      final keep = pinned[id] ?? const <Card>[];
      for (final c in state.hands[id]!) {
        if (!keep.any((k) => identical(k, c))) pool.add(c);
      }
    }
    pool.sort((a, b) => cardSlot(a).compareTo(cardSlot(b)));
    return UnseenCards._(
      others,
      {idAt(1): 0, idAt(2): 1, idAt(3): 2},
      pinned,
      pool,
      {
        for (final id in others)
          id: state.hands[id]!.length - (pinned[id]?.length ?? 0),
      },
    );
  }
}

/// Deals the unseen cards so that each card lands with each player as
/// often as the belief net says: the deals follow the maximum-entropy
/// distribution over deals with the right hand sizes whose per-card
/// marginals are the belief.
///
/// The belief's marginals need not fit the hand sizes (its column sums are
/// the expected hand sizes, which the net only approximates), so they are
/// first fitted to them ([target]: Sinkhorn scaling of rows to 1 and
/// columns to the room in each hand, the closest such matrix in KL
/// divergence). Deals then come from `P(deal) ∝ Π w[card][holder]` over the
/// deals with the right hand sizes, with the weights `w` scaled until the
/// exact marginals of that distribution (a dynamic program over the cards
/// and the counts dealt so far) match the target.
///
/// Built once per decision; [deal] then costs a pass over the cards. Plain
/// `+ * /` (no `exp`), so the web build deals the same worlds.
class MatchedDealer implements WorldDealer {
  final UnseenCards unseen;

  /// The players a pool card can go to (room > 0), at most three.
  final List<String> _ids;
  final List<int> _room;

  /// `target[i][j]`: the fitted probability that pool card i goes to
  /// `_ids[j]`.
  final List<List<double>> target;

  /// The weights of the deal distribution: card i to player j at
  /// `i * 3 + j`.
  Float64List _w = Float64List(0);

  /// The (normalized) weight of finishing the deal from card i with counts
  /// (a, b) dealt to players 0 and 1, at `i * _states + a * _stride + b`.
  Float64List _back = Float64List(0);

  /// Largest difference between the deal distribution's marginals and
  /// [target] after the fit.
  double fitError = 0;

  MatchedDealer(
    GameEngineState state,
    String actorId,
    List<List<double>> holders, {
    int sinkhornIterations = 200,
    int fitIterations = 100,
    double tolerance = 1e-4,
  }) : this._(
         UnseenCards.of(state, actorId),
         holders,
         sinkhornIterations,
         fitIterations,
         tolerance,
       );

  MatchedDealer._(
    this.unseen,
    List<List<double>> holders,
    int sinkhornIterations,
    int fitIterations,
    double tolerance,
  ) : _ids = [
        for (final id in unseen.others)
          if (unseen.room[id]! > 0) id,
      ],
      _room = [],
      target = [] {
    _room.addAll([for (final id in _ids) unseen.room[id]!]);
    while (_room.length < 3) {
      _room.add(0);
    }
    final pool = unseen.pool;
    for (final card in pool) {
      final slot = cardSlot(card);
      target.add([
        for (var j = 0; j < 3; j++)
          if (j < _ids.length)
            (slot >= 0 ? holders[slot][unseen.relative[_ids[j]]!] : 1.0) + 1e-3
          else
            0.0,
      ]);
    }
    _sinkhorn(sinkhornIterations);
    _w = Float64List.fromList([for (final row in target) ...row]);
    for (var it = 0; it < fitIterations; it++) {
      final m = marginals();
      fitError = 0;
      for (var i = 0; i < pool.length; i++) {
        for (var j = 0; j < 3; j++) {
          final t = target[i][j];
          fitError = max(fitError, (m[i][j] - t).abs());
          if (m[i][j] > 0) _w[i * 3 + j] *= t / m[i][j];
        }
      }
      if (fitError < tolerance) break;
    }
    _backward();
  }

  /// Scales [target]'s rows to 1 and its columns to the room in each hand.
  void _sinkhorn(int iterations) {
    final n = target.length;
    for (var it = 0; it < iterations; it++) {
      for (var j = 0; j < 3; j++) {
        if (_room[j] == 0) continue;
        var sum = 0.0;
        for (var i = 0; i < n; i++) {
          sum += target[i][j];
        }
        final f = _room[j] / sum;
        for (var i = 0; i < n; i++) {
          target[i][j] *= f;
        }
      }
      for (var i = 0; i < n; i++) {
        final row = target[i];
        final sum = row[0] + row[1] + row[2];
        for (var j = 0; j < 3; j++) {
          row[j] /= sum;
        }
      }
    }
  }

  int get _stride => _room[1] + 1;
  int get _states => (_room[0] + 1) * _stride;

  // The deal walks the cards in pool order through the states (a, b):
  // the counts dealt to players 0 and 1; c = i - a - b went to player 2.
  // Card i can go to player 0 when a < room0, to 1 when b < room1, to 2
  // when c < room2. The sums below run in the same order as the plain
  // `+ *` of the definitions, so native and web deal the same worlds.

  void _backward() {
    final n = unseen.pool.length;
    final states = _states;
    final stride = _stride;
    final r0 = _room[0];
    final r1 = _room[1];
    final r2 = _room[2];
    // Entries of unreachable states are never written: they stay 0.
    if (_back.length != (n + 1) * states) _back = Float64List((n + 1) * states);
    final back = _back;
    final w = _w;
    back[n * states + r0 * stride + r1] = 1;
    for (var i = n - 1; i >= 0; i--) {
      final at = i * states;
      final next = at + states;
      final w0 = w[i * 3];
      final w1 = w[i * 3 + 1];
      final w2 = w[i * 3 + 2];
      var total = 0.0;
      for (var a = 0; a <= r0; a++) {
        for (var b = 0; b <= r1; b++) {
          final c = i - a - b;
          if (c < 0 || c > r2) continue;
          final k = a * stride + b;
          var s = 0.0;
          if (a < r0) s += w0 * back[next + k + stride];
          if (b < r1) s += w1 * back[next + k + 1];
          if (c < r2) s += w2 * back[next + k];
          back[at + k] = s;
          total += s;
        }
      }
      if (total > 0) {
        for (var k = at; k < next; k++) {
          back[k] /= total;
        }
      }
    }
  }

  /// The exact probability that pool card i goes to player j under the
  /// current weights (`[i][j]`, j as in [target]).
  List<List<double>> marginals() {
    _backward();
    final n = unseen.pool.length;
    final states = _states;
    final stride = _stride;
    final r0 = _room[0];
    final r1 = _room[1];
    final r2 = _room[2];
    final back = _back;
    final w = _w;
    final forward = Float64List(states);
    final next = Float64List(states);
    forward[0] = 1;
    final out = <List<double>>[];
    for (var i = 0; i < n; i++) {
      var m0 = 0.0;
      var m1 = 0.0;
      var m2 = 0.0;
      final after = (i + 1) * states;
      final w0 = w[i * 3];
      final w1 = w[i * 3 + 1];
      final w2 = w[i * 3 + 2];
      next.fillRange(0, states, 0);
      for (var a = 0; a <= r0; a++) {
        for (var b = 0; b <= r1; b++) {
          final k = a * stride + b;
          final f = forward[k];
          if (f == 0) continue;
          final c = i - a - b;
          if (c < 0 || c > r2) continue;
          if (a < r0) {
            final x = f * w0;
            m0 += x * back[after + k + stride];
            next[k + stride] += x;
          }
          if (b < r1) {
            final x = f * w1;
            m1 += x * back[after + k + 1];
            next[k + 1] += x;
          }
          if (c < r2) {
            final x = f * w2;
            m2 += x * back[after + k];
            next[k] += x;
          }
        }
      }
      final z = m0 + m1 + m2;
      out.add([m0 / z, m1 / z, m2 / z]);
      var total = 0.0;
      for (var k = 0; k < states; k++) {
        total += next[k];
      }
      for (var k = 0; k < states; k++) {
        forward[k] = next[k] / total;
      }
    }
    return out;
  }

  /// One deal: the pinned cards and the pool dealt by the fitted
  /// distribution.
  @override
  Deal deal(Random random) {
    final holders = dealHolders(random);
    final dealt = <String, List<Card>>{
      for (final id in unseen.others) id: [...?unseen.pinned[id]],
    };
    for (final (i, card) in unseen.pool.indexed) {
      dealt[_ids[holders[i]]]!.add(card);
    }
    return dealt;
  }

  /// The pool part of a [deal] (the same deal for the same [random]): pool
  /// card i goes to `_ids[holders[i]]`, as an index into [holderIds].
  Int32List dealHolders(Random random) {
    final n = unseen.pool.length;
    final states = _states;
    final stride = _stride;
    final r0 = _room[0];
    final r1 = _room[1];
    final r2 = _room[2];
    final back = _back;
    final w = _w;
    final holders = Int32List(n);
    var a = 0;
    var b = 0;
    for (var i = 0; i < n; i++) {
      final k = a * stride + b;
      final after = (i + 1) * states;
      final c = i - a - b;
      final valid = c >= 0 && c <= r2;
      var p0 = 0.0;
      var p1 = 0.0;
      var p2 = 0.0;
      var total = 0.0;
      if (valid && a < r0) {
        p0 = w[i * 3] * back[after + k + stride];
        total += p0;
      }
      if (valid && b < r1) {
        p1 = w[i * 3 + 1] * back[after + k + 1];
        total += p1;
      }
      if (valid && c < r2) {
        p2 = w[i * 3 + 2] * back[after + k];
        total += p2;
      }
      var x = random.nextDouble() * total;
      var pick = -1;
      if (p0 > 0) {
        pick = 0;
        x -= p0;
      }
      if (!(pick >= 0 && x <= 0) && p1 > 0) {
        pick = 1;
        x -= p1;
      }
      if (!(pick >= 0 && x <= 0) && p2 > 0) {
        pick = 2;
      }
      if (pick < 0) {
        throw StateError('MatchedDealer: no player can take card $i');
      }
      holders[i] = pick;
      if (pick == 0) a++;
      if (pick == 1) b++;
    }
    return holders;
  }

  /// The players [dealHolders] deals the pool to.
  List<String> get holderIds => _ids;
}

/// The whole-hand features the structure heads predict ([BeliefStructure]),
/// of one hand: four of a kind, straight flush, high cards (0..6).
(bool, bool, int) handStructure(List<Card> hand) {
  final held = List<bool>.filled(CardKnowledge.slotCount, false);
  for (final card in hand) {
    final slot = cardSlot(card);
    if (slot >= 0) held[slot] = true;
  }
  var four = false;
  for (var rank = 0; rank < 13 && !four; rank++) {
    four = held[rank] && held[13 + rank] && held[26 + rank] && held[39 + rank];
  }
  var flush = false;
  for (var colour = 0; colour < 4 && !flush; colour++) {
    var run = 0;
    for (var rank = 0; rank < 13 && !flush; rank++) {
      run = held[colour * 13 + rank] ? run + 1 : 0;
      flush = run >= 5;
    }
  }
  var high = 0;
  for (final slot in _highSlots) {
    if (held[slot]) high++;
  }
  return (four, flush, high);
}

/// The four Aces, the Phoenix and the Dragon.
const _highSlots = [12, 25, 38, 51, 54, 55];

/// [handStructure] of every player of a [MatchedDealer.dealHolders] deal,
/// from bitmasks of the cards (no [Deal] built): the probes of a
/// [StructureFilter].
class _Probe {
  /// Per player (as in `ids`): the pinned cards' masks, one per colour
  /// (bit = rank, 0 = 2 .. 12 = Ace), and their Phoenix and Dragon.
  final Int32List _pinnedColours;
  final Int32List _pinnedHigh;

  /// Per pool card: its colour (-1 for the specials), its rank bit, and 1
  /// if it is the Phoenix or the Dragon.
  final Int32List _colour;
  final Int32List _bit;
  final Int32List _high;

  /// The player (index into `ids`) of each of the dealer's holders.
  final Int32List _player;

  final Int32List _colours;
  final Int32List _highs;

  _Probe(MatchedDealer dealer, List<String> ids)
    : _pinnedColours = Int32List(ids.length * 4),
      _pinnedHigh = Int32List(ids.length),
      _colour = Int32List(dealer.unseen.pool.length),
      _bit = Int32List(dealer.unseen.pool.length),
      _high = Int32List(dealer.unseen.pool.length),
      _player = Int32List.fromList([
        for (final id in dealer.holderIds) ids.indexOf(id),
      ]),
      _colours = Int32List(ids.length * 4),
      _highs = Int32List(ids.length) {
    for (var p = 0; p < ids.length; p++) {
      for (final card in dealer.unseen.pinned[ids[p]] ?? const <Card>[]) {
        final slot = cardSlot(card);
        if (slot < 0) continue;
        if (slot < 52) {
          _pinnedColours[p * 4 + slot ~/ 13] |= 1 << (slot % 13);
        } else if (slot == CardKnowledge.phoenixSlot ||
            slot == CardKnowledge.dragonSlot) {
          _pinnedHigh[p]++;
        }
      }
    }
    for (final (i, card) in dealer.unseen.pool.indexed) {
      final slot = cardSlot(card);
      _colour[i] = slot >= 0 && slot < 52 ? slot ~/ 13 : -1;
      _bit[i] = slot >= 0 && slot < 52 ? 1 << (slot % 13) : 0;
      _high[i] =
          slot == CardKnowledge.phoenixSlot || slot == CardKnowledge.dragonSlot
          ? 1
          : 0;
    }
  }

  /// [StructureFilter._levels] of the deal [holders].
  List<int> levels(Int32List holders) {
    final colours = _colours..setAll(0, _pinnedColours);
    final highs = _highs..setAll(0, _pinnedHigh);
    for (var i = 0; i < holders.length; i++) {
      final p = _player[holders[i]];
      final colour = _colour[i];
      if (colour >= 0) colours[p * 4 + colour] |= _bit[i];
      highs[p] += _high[i];
    }
    const ace = 1 << 12;
    final row = <int>[];
    for (var p = 0; p < highs.length; p++) {
      final c0 = colours[p * 4];
      final c1 = colours[p * 4 + 1];
      final c2 = colours[p * 4 + 2];
      final c3 = colours[p * 4 + 3];
      var flush = false;
      for (final m in [c0, c1, c2, c3]) {
        if (m & (m >> 1) & (m >> 2) & (m >> 3) & (m >> 4) != 0) flush = true;
      }
      var high = highs[p];
      for (final m in [c0, c1, c2, c3]) {
        if (m & ace != 0) high++;
      }
      row
        ..add(c0 & c1 & c2 & c3 != 0 ? 1 : 0)
        ..add(flush ? 1 : 0)
        ..add(high);
    }
    return row;
  }
}

/// Rejection by the belief's structure heads: accepts a deal with
/// probability proportional to `Π a[feature][value]` over each player's
/// four of a kind, straight flush and high-card count, with the factors
/// `a` raked (iterative proportional fitting on `probes` deals of the
/// dealer) so that the accepted deals' features follow the heads, as far
/// as the probes show them. Product factors are the maximum-entropy
/// correction: the per-card marginals move only as far as the features
/// need.
class StructureFilter {
  final Map<String, int> _relative;
  final List<String> _ids;

  /// `_factor[f][v]`, f = 3 * player + (0 four, 1 flush, 2 high).
  final List<List<double>> _factor;
  double _cap = 1;

  /// Share of the probes accepted (the expected acceptance rate). Never 0:
  /// a factor drops to 0 only for a value whose feature has another value
  /// the probes show with a positive target, so some probes keep weight.
  /// With belief v2 on 84 states of heuristic games: median 0.26, 6 %
  /// below 1/32, where `dealUnseen`'s 64 tries often end on a rejected
  /// deal, which it keeps.
  double acceptance = 1;

  final Random _random;

  StructureFilter(
    MatchedDealer dealer,
    BeliefStructure structure,
    Random random, {
    int probes = 256,
    int iterations = 30,
  }) : _relative = dealer.unseen.relative,
       _ids = [...dealer.unseen.others],
       _factor = [],
       _random = Random(random.nextInt(1 << 30)) {
    final targets = <List<double>>[];
    for (final id in _ids) {
      final k = _relative[id]!;
      final four = structure.fourOfAKind[k];
      final flush = structure.straightFlush[k];
      targets
        ..add([1 - four, four])
        ..add([1 - flush, flush])
        ..add(structure.highCards[k]);
    }
    for (final t in targets) {
      _factor.add(List<double>.filled(t.length, 1));
    }
    // The probes' distinct feature rows (a few dozen of the 256) and how
    // many probes show each.
    final features = _factor.length;
    final base = _factor.fold(1, (most, f) => max(most, f.length));
    final seen = <int, int>{};
    final rows = <List<int>>[];
    final count = <double>[];
    final probe = _Probe(dealer, _ids);
    for (var p = 0; p < probes; p++) {
      final row = probe.levels(dealer.dealHolders(_random));
      final key = row.fold(0, (key, level) => key * base + level);
      final at = seen.putIfAbsent(key, () {
        rows.add(row);
        count.add(0);
        return rows.length - 1;
      });
      count[at]++;
    }
    // Each row's weight, kept up to date as one factor changes at a time.
    final weight = [for (final row in rows) _weightOf(row)];
    for (var it = 0; it < iterations; it++) {
      for (var f = 0; f < features; f++) {
        final factor = _factor[f];
        final mass = List<double>.filled(factor.length, 0);
        var total = 0.0;
        for (var u = 0; u < rows.length; u++) {
          final m = count[u] * weight[u];
          mass[rows[u][f]] += m;
          total += m;
        }
        // Values the probes never show keep their factor; the others share
        // the target mass of the values the probes can reach.
        var reach = 0.0;
        for (var v = 0; v < mass.length; v++) {
          if (mass[v] > 0) reach += targets[f][v];
        }
        if (reach <= 0) continue;
        final ratio = List<double>.filled(factor.length, 1);
        for (var v = 0; v < mass.length; v++) {
          if (mass[v] > 0) {
            ratio[v] = targets[f][v] / reach / (mass[v] / total);
            factor[v] *= ratio[v];
          }
        }
        for (var u = 0; u < rows.length; u++) {
          weight[u] *= ratio[rows[u][f]];
        }
      }
    }
    var sum = 0.0;
    _cap = 0;
    for (var u = 0; u < rows.length; u++) {
      final w = _weightOf(rows[u]);
      sum += count[u] * w;
      _cap = max(_cap, w);
    }
    acceptance = _cap > 0 ? sum / probes / _cap : 1;
  }

  List<int> _levels(Deal deal) => [
    for (final id in _ids)
      ...() {
        final (four, flush, high) = handStructure(deal[id] ?? const <Card>[]);
        return [if (four) 1 else 0, if (flush) 1 else 0, high];
      }(),
  ];

  double _weightOf(List<int> levels) {
    var w = 1.0;
    for (var f = 0; f < levels.length; f++) {
      w *= _factor[f][levels[f]];
    }
    return w;
  }

  /// The deal's relative weight (1 = as often as the dealer deals it).
  double weight(Deal deal) => _weightOf(_levels(deal));

  /// Keeps [deal] with probability [weight] over the largest probe weight.
  bool accept(Deal deal) => _random.nextDouble() * _cap < weight(deal);
}
