import 'dart:math';
import 'dart:typed_data';

import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/safetensors.dart';
import 'package:tichu/agents/table_relationships.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// Rank-token value transformer (`rl/value_transformer.py` with
/// `rank_tokens`, exported by `rl/value_export.py`): the round outcome from
/// the full deal, as seen by the player to move.
///
/// Inputs: the player's state features `s` (`encodeStateFeatures`) and
/// who holds every card slot `h` (-1 the player or played, 0 left
/// opponent, 1 partner, 2 right opponent). 19 tokens: a public token (trick,
/// seats, self, settlement, endgame context), 4 seat tokens (hand structure)
/// and 14 card tokens (one per rank, one for the specials: where each of
/// their 4 cards is). The head reads the public token.
class ValueTransformer {
  final int dim;
  final int heads;
  final bool context;

  /// Whether the head is factored ([outcomeClasses] logits, then the
  /// expected difference per class) or one scalar difference.
  final bool factored;

  /// Points per output unit.
  final double scale;

  final TokenEncoder _encoder;
  final Float64List _rank;
  final _Linear _holders;
  final Float64List _seat;
  final _Linear _structure;
  final _Linear _public;
  final _Norm _norm;
  final _Linear _head0;
  final _Linear _head2;

  ValueTransformer._(
    this.dim,
    this.heads,
    this.context,
    this.factored,
    this.scale,
    this._encoder,
    this._rank,
    this._holders,
    this._seat,
    this._structure,
    this._public,
    this._norm,
    this._head0,
    this._head2,
  );

  /// The value net in [bytes]; [encoder] runs its encoder layers (null:
  /// the Dart layers).
  factory ValueTransformer.fromSafetensorsBytes(
    Uint8List bytes, {
    TokenEncoderFactory? encoder,
  }) {
    final file = Safetensors.parse(bytes);
    if (file.meta('kind') != 'value_transformer') {
      throw const FormatException('not a value transformer');
    }
    return ValueTransformer.read(file, encoder: encoder);
  }

  /// The trunk and value head in [file], their tensors named with [prefix]
  /// (a play net's trunk: `trunk.`); [encoder] runs the encoder layers
  /// (null: the Dart layers).
  factory ValueTransformer.read(
    Safetensors file, {
    String prefix = '',
    TokenEncoderFactory? encoder,
  }) {
    if (file.meta('tokens') != 'rank') {
      throw const FormatException('not a rank-token transformer');
    }
    final dim = int.parse(file.meta('dim'));
    final heads = int.parse(file.meta('heads'));
    final layers = int.parse(file.meta('layers'));
    final context = file.meta('context') == 'true';
    final factored = file.meta('head') == 'factored';
    _Linear linear(String name, int outputs, int inputs) => _Linear(
      file.tensor('$prefix$name.weight', [outputs, inputs]),
      file.tensor('$prefix$name.bias', [outputs]),
      inputs,
    );
    _Norm norm(String name) => _Norm(
      file.tensor('$prefix$name.weight', [dim]),
      file.tensor('$prefix$name.bias', [dim]),
    );
    return ValueTransformer._(
      dim,
      heads,
      context,
      factored,
      double.parse(file.meta('scale')),
      (encoder ?? dartTokenEncoder)(
        file,
        prefix,
        dim: dim,
        heads: heads,
        layers: layers,
      ),
      file.tensor('${prefix}rank.weight', [_ranks + 1, dim]),
      linear('holders', dim, _suits * _locations),
      file.tensor('${prefix}seat.weight', [4, dim]),
      linear('structure', dim, handStructureCount),
      linear('public', dim, _publicCount + (context ? endgameContextCount : 0)),
      norm('norm'),
      linear('head.0', dim, dim),
      linear('head.2', factored ? 2 * outcomeClasses : 1, dim),
    );
  }

  /// The round's outcome for [playerId] in [snapshot], whose hands are all
  /// known (a world of the search).
  RoundOutcome estimate(GameSnapshot snapshot, String playerId) =>
      estimateAll([(snapshot, playerId)]).single;

  /// [estimate] of every (snapshot, player) of [positions], with the
  /// encoder run on them as one batch.
  List<RoundOutcome> estimateAll(List<(GameSnapshot, String)> positions) => [
    for (final out in outputsAll([
      for (final (snapshot, id) in positions)
        encodeTransformerInputs(snapshot, id),
    ]))
      outcome(out),
  ];

  /// The head's raw outputs for state features [s] and holders [h].
  Float64List outputs(List<double> s, List<int> h) =>
      outputsAll([(s, h)]).single;

  /// [outputs] of every (s, h) of [inputs], the encoder run as one batch.
  List<Float64List> outputsAll(List<(List<double>, List<int>)> inputs) {
    final tokens = [for (final (s, h) in inputs) _valueTokens(s, h)];
    _encoder.encodeAll(tokens, allTokens: false);
    return [for (final x in tokens) head(_norm.applied(x[0], dim))];
  }

  /// The embedded tokens of state features [s] and holders [h].
  List<Float64List> _valueTokens(List<double> s, List<int> h) {
    final hands = transformerHands(s, h);
    final where = Float64List(_cards * _locations);
    for (var c = 0; c < _cards; c++) {
      var loc = _locations - 1;
      for (var k = 0; k < 4; k++) {
        if (hands[k][c] > 0) loc = k;
      }
      where[c * _locations + loc] = 1;
    }
    return _embed(publicInputs(s, hands), [
      for (final hand in hands) handStructure(hand),
    ], where);
  }

  /// The public token's inputs: trick, seats, self, the settlement of
  /// [hands] (mine, left, partner, right; probabilities give its
  /// expectation, as the settlement is linear in them) and the endgame
  /// context.
  List<double> publicInputs(List<double> s, List<Float64List> hands) => [
    ...s.sublist(_trick, _trick + 20),
    ...s.sublist(_seats, _seats + 27),
    ...s.sublist(_self, _self + 15),
    ...settlement(s, hands),
    if (context) ...endgameContext(s),
  ];

  /// The trunk's normed token outputs: [publicInputs], the seats' hand
  /// [structures] (me, left, partner, right) and [where] each card slot is
  /// (slot * 5 + location: mine, left, partner, right, played; one-hot, or
  /// a play net's beliefs). Only token 0 (the head's input) unless
  /// [allTokens]: then the public token, 4 seat tokens and 14 rank tokens.
  List<Float64List> tokenStates(
    List<double> publicInputs,
    List<List<double>> structures,
    Float64List where, {
    required bool allTokens,
  }) {
    final x = _embed(publicInputs, structures, where);
    _encoder.encode(x, allTokens: allTokens);
    return [
      for (var t = 0; t < (allTokens ? _tokens : 1); t++)
        _norm.applied(x[t], dim),
    ];
  }

  /// The tokens before the encoder (see [tokenStates]).
  List<Float64List> _embed(
    List<double> publicInputs,
    List<List<double>> structures,
    Float64List where,
  ) {
    final x = List<Float64List>.generate(_tokens, (_) => Float64List(dim));
    _public.apply(publicInputs, x[0]);
    for (var k = 0; k < 4; k++) {
      _structure.apply(structures[k], x[1 + k]);
      for (var d = 0; d < dim; d++) {
        x[1 + k][d] += _seat[k * dim + d];
      }
    }
    final holders = Float64List(_suits * _locations);
    for (var r = 0; r <= _ranks; r++) {
      for (var suit = 0; suit < _suits; suit++) {
        final slot = r < _ranks ? suit * _ranks + r : _specials + suit;
        for (var l = 0; l < _locations; l++) {
          holders[suit * _locations + l] = where[slot * _locations + l];
        }
      }
      final token = x[5 + r];
      _holders.apply(holders, token);
      for (var d = 0; d < dim; d++) {
        token[d] += _rank[r * dim + d];
      }
    }
    return x;
  }

  /// The value head's raw outputs for the public token's state [y0].
  Float64List head(Float64List y0) {
    final hidden = Float64List(dim);
    _head0.apply(y0, hidden);
    for (var d = 0; d < dim; d++) {
      hidden[d] = max(0, hidden[d]);
    }
    final out = Float64List(_head2.outputs);
    _head2.apply(hidden, out);
    return out;
  }

  /// The outcome of [outputs]: class probabilities and the expected
  /// difference per class (points, the player's team minus the other).
  RoundOutcome outcome(Float64List outputs) {
    if (!factored) {
      return RoundOutcome.scalar(outputs[0] * scale);
    }
    var top = outputs[0];
    for (var c = 1; c < outcomeClasses; c++) {
      top = max(top, outputs[c]);
    }
    final p = Float64List(outcomeClasses);
    var z = 0.0;
    for (var c = 0; c < outcomeClasses; c++) {
      z += p[c] = exp(outputs[c] - top);
    }
    final diff = Float64List(outcomeClasses);
    for (var c = 0; c < outcomeClasses; c++) {
      p[c] /= z;
      diff[c] = outputs[outcomeClasses + c] * scale;
    }
    diff[0] = doubleVictoryPoints;
    diff[1] = -doubleVictoryPoints;
    return RoundOutcome(p, diff);
  }
}

/// Outcome classes of the factored head: double victory of the player's
/// team, of the other team, then `2 + 4 * first + last` with the seats
/// relative to the player (0 self, 1 left, 2 partner, 3 right).
const int outcomeClasses = 18;

/// The card-point difference of a double victory.
const double doubleVictoryPoints = 200;

/// How a round ends: a probability and the expected card-point difference
/// (the player's team minus the other, calls left out) per outcome class.
class RoundOutcome {
  final Float64List probability;
  final Float64List difference;

  const RoundOutcome(this.probability, this.difference);

  /// A scalar head: the difference only, as if one certain class.
  factory RoundOutcome.scalar(double difference) => RoundOutcome(
    Float64List.fromList([0, 0, 1, ...List.filled(outcomeClasses - 3, 0)]),
    Float64List.fromList([
      doubleVictoryPoints,
      -doubleVictoryPoints,
      difference,
      ...List.filled(outcomeClasses - 3, 0),
    ]),
  );

  /// Expected card-point difference.
  double get diff {
    var v = 0.0;
    for (var c = 0; c < outcomeClasses; c++) {
      v += probability[c] * difference[c];
    }
    return v;
  }

  /// P(double victory) of the player's team and of the other team.
  double get doubleUs => probability[0];
  double get doubleThem => probability[1];

  /// P(relative seat goes out first) for self, left, partner, right; a
  /// double victory splits evenly between the two partners.
  List<double> get firstOut {
    final p = [
      probability[0] / 2,
      probability[1] / 2,
      probability[0] / 2,
      probability[1] / 2,
    ];
    for (var c = 2; c < outcomeClasses; c++) {
      p[(c - 2) ~/ 4] += probability[c];
    }
    return p;
  }
}

const int _cards = 56;
const int _ranks = 13;
const int _suits = 4;
const int _locations = 5;
const int _specials = 52;
const int _mahjong = 52;
const int _dog = 53;
const int _phoenix = 54;
const int _dragon = 55;
const int _tokens = 1 + 4 + _ranks + 1;
const int _trick = 129;
const int _seats = 149;
const int _self = 176;
const int _publicCount = 20 + 27 + 15 + settlementCount;
const int _straight = 5;

/// Features per hand of [handStructure], of [settlement] and of
/// [endgameContext].
const int handStructureCount = 28;
const int settlementCount = 19;
const int endgameContextCount = 10;

/// The transformer's inputs for [playerId] in [snapshot]: the state
/// features and who holds each card slot (-1 the player or nobody, 0 left
/// opponent, 1 partner, 2 right opponent).
(List<double>, List<int>) encodeTransformerInputs(
  GameSnapshot snapshot,
  String playerId,
) {
  final table = TableRelationships(snapshot, playerId);
  final holders = [
    table.playerBySeat(table.leftSeat()).id,
    table.partnerId!,
    table.playerBySeat(table.rightSeat()).id,
  ];
  final h = List<int>.filled(CardKnowledge.slotCount, -1);
  for (var k = 0; k < 3; k++) {
    for (final card in snapshot.hands[holders[k]] ?? const <Card>[]) {
      final slot = cardSlot(card);
      if (slot >= 0) h[slot] = k;
    }
  }
  return (encodeStateFeatures(snapshot: snapshot, playerId: playerId), h);
}

/// The 4 hands (self, left, partner, right) as 56-slot bitmaps.
List<Float64List> transformerHands(List<double> s, List<int> h) {
  final hands = [
    Float64List.fromList(s.sublist(0, _cards)),
    for (var k = 0; k < 3; k++) Float64List(_cards),
  ];
  for (var c = 0; c < _cards; c++) {
    if (h[c] >= 0) hands[1 + h[c]][c] = 1;
  }
  return hands;
}

/// `value_inputs.hand_structure` of one hand (56-slot bitmap).
List<double> handStructure(List<double> hand) {
  final counts = List<double>.filled(_ranks, 0);
  for (var suit = 0; suit < _suits; suit++) {
    for (var r = 0; r < _ranks; r++) {
      counts[r] += hand[suit * _ranks + r];
    }
  }
  final phoenix = hand[_phoenix];
  // The Mah Jong counts as rank 1 in a straight.
  final ranks = [hand[_mahjong], for (final c in counts) _flag(c > 0)];
  final through = _runsThrough(ranks);
  var flush = 0.0;
  for (var suit = 0; suit < _suits; suit++) {
    flush = max(
      flush,
      _longestRun(hand.sublist(suit * _ranks, (suit + 1) * _ranks)),
    );
  }
  final pairs = [for (final c in counts) _flag(c >= 2)];
  var singles = 0.0;
  var top = 0.0;
  var triples = 0.0;
  var quads = 0.0;
  for (var r = 0; r < _ranks; r++) {
    if (counts[r] == 1 && through[r + 1] < _straight) singles++;
    if (counts[r] > 0) top = r + 2.0;
    if (counts[r] >= 3) triples++;
    if (counts[r] == 4) quads++;
  }
  if (through[0] < _straight) singles += hand[_mahjong];
  singles += hand[_dog] + hand[_dragon];
  final pairCount = pairs.reduce((a, b) => a + b);
  return [
    for (final c in counts) c / 4,
    ...hand.sublist(_specials, _cards),
    hand.reduce((a, b) => a + b) / 14,
    pairCount / 7,
    triples / 4,
    quads,
    _flag(flush >= _straight),
    _longestRunWithWild(ranks, phoenix) / 14,
    _longestRun(pairs) / 7,
    _flag(triples > 0 && pairCount >= 2),
    singles / 14,
    (counts[12] + phoenix + hand[_dragon]) / 6,
    top / 14,
  ];
}

double _flag(bool b) => b ? 1 : 0;

double _longestRun(List<double> present) {
  var run = 0.0;
  var best = 0.0;
  for (final p in present) {
    run = (run + 1) * p;
    best = max(best, run);
  }
  return best;
}

List<double> _runsThrough(List<double> present) {
  final n = present.length;
  final fwd = List<double>.filled(n, 0);
  final bwd = List<double>.filled(n, 0);
  var run = 0.0;
  for (var i = 0; i < n; i++) {
    fwd[i] = run = (run + 1) * present[i];
  }
  run = 0;
  for (var i = n - 1; i >= 0; i--) {
    bwd[i] = run = (run + 1) * present[i];
  }
  return [for (var i = 0; i < n; i++) max(0, fwd[i] + bwd[i] - 1) * present[i]];
}

double _longestRunWithWild(List<double> present, double wild) {
  var plain = 0.0;
  var filled = 0.0;
  var best = 0.0;
  for (final p in present) {
    filled = p > 0 ? filled + 1 : (plain + 1) * wild;
    plain = (plain + 1) * p;
    best = max(best, max(plain, filled));
  }
  return best;
}

double _cardPoints(int slot) {
  if (slot == _dragon) return 25;
  if (slot == _phoenix) return -25;
  if (slot >= _specials) return 0;
  return switch (slot % _ranks + 2) {
    5 => 5,
    10 || 13 => 10,
    _ => 0,
  };
}

/// `value_inputs.settlement`: the round's scoring applied to what is known.
List<double> settlement(List<double> s, List<Float64List> hands) {
  const us = [1.0, -1.0, 1.0, -1.0];
  final won = [s[_self + 4], for (var k = 0; k < 3; k++) s[_seats + 9 * k + 7]];
  final out = [0.0, for (var k = 0; k < 3; k++) s[_seats + 9 * k + 3]];
  final first = [0.0, for (var k = 0; k < 3; k++) s[_seats + 9 * k + 4]];
  final inHand = [
    for (final hand in hands)
      [for (var c = 0; c < _cards; c++) hand[c] * _cardPoints(c)]
              .reduce((a, b) => a + b) /
          100,
  ];
  var firstKnown = 0.0;
  var firstTeam = 0.0;
  var total = 0.0;
  var wonUs = 0.0;
  var wonThem = 0.0;
  for (var i = 0; i < 4; i++) {
    firstKnown += first[i];
    firstTeam += first[i] * us[i];
    total += won[i] * us[i];
    if (us[i] > 0) {
      wonUs += won[i];
    } else {
      wonThem += won[i];
    }
  }
  final applies = [for (var i = 0; i < 4; i++) firstKnown * (1 - out[i])];
  return [
    wonUs,
    wonThem,
    s[_trick + 10] * 50 / 100,
    s[_trick + 11] + s[_trick + 13],
    ...inHand,
    _flag(firstTeam > 0),
    _flag(firstTeam < 0),
    out.reduce((a, b) => a + b) / 4,
    for (var i = 0; i < 4; i++)
      (total - won[i] * us[i] + won[i] * firstTeam - inHand[i] * us[i]) *
          applies[i],
    ...applies,
  ];
}

/// `value_inputs.endgame_context`: who is still in and how the trick closes.
List<double> endgameContext(List<double> s) {
  final out = [0.0, for (var k = 0; k < 3; k++) s[_seats + 9 * k + 3]];
  final active = [for (final o in out) 1 - o];
  final next = List<double>.filled(3, 0);
  var free = 1.0;
  for (var k = 0; k < 3; k++) {
    next[k] = active[k + 1] * free;
    free *= 1 - active[k + 1];
  }
  var winnerOut = 0.0;
  var winnerActive = 0.0;
  for (var i = 0; i < 4; i++) {
    winnerOut += s[_trick + 11 + i] * out[i];
    winnerActive += s[_trick + 11 + i] * active[i];
  }
  final passes = s[_trick + 15] * 3;
  final lead = s[_trick];
  final activeCount = active.reduce((a, b) => a + b);
  final others = activeCount - winnerActive;
  return [
    ...active,
    activeCount / 4,
    ...next,
    winnerOut,
    max(0, others - passes) * (1 - lead) / 3,
  ];
}

/// `out = weight * x + bias`.
///
/// Natively in float32 lanes of 4 ([_SimdLinear]); where Float32x4 is
/// emulated (dart2js: an object per operation, ~2x slower than plain
/// doubles even before the 4-token blocking) in float64 ([_Float64Linear]).
abstract class _Linear {
  factory _Linear(
    Float64List weight,
    Float64List bias,
    int inputs, {
    bool simd = _simdByDefault,
  }) => simd
      ? _SimdLinear(weight, bias, inputs)
      : _Float64Linear(weight, bias, inputs);

  int get outputs;

  void apply(List<double> x, Float64List out);

  /// [apply] of the first [n] of [xs] into [outs], bit for bit the same.
  void applyAll(List<Float64List> xs, List<Float64List> outs, int n);
}

/// Whether [_Linear]s default to Float32x4: not on the web, where it is
/// emulated (as Flutter's `kIsWeb`).
const bool _simdByDefault = !bool.fromEnvironment('dart.library.js_interop');

/// [_Linear] in float32 lanes of 4 (Float32x4: SSE / NEON natively), about
/// 4x the float64 loop; the inputs are padded to a multiple of 4 with zero
/// weights.
class _SimdLinear implements _Linear {
  final Float32x4List _weight;
  final Float64List bias;
  final int inputs;
  final int _lanes;
  final Float32List _x;
  final Float32x4List _x4;

  factory _SimdLinear(Float64List weight, Float64List bias, int inputs) {
    final lanes = (inputs + 3) ~/ 4;
    final padded = Float32List(bias.length * lanes * 4);
    for (var o = 0; o < bias.length; o++) {
      for (var i = 0; i < inputs; i++) {
        padded[o * lanes * 4 + i] = weight[o * inputs + i];
      }
    }
    return _SimdLinear._(
      Float32x4List.view(padded.buffer),
      bias,
      inputs,
      lanes,
      Float32List(lanes * 4),
    );
  }

  _SimdLinear._(this._weight, this.bias, this.inputs, this._lanes, this._x)
    : _x4 = Float32x4List.view(_x.buffer),
      _xs = Float32List(4 * _lanes * 4);

  /// Four inputs side by side for [applyAll].
  final Float32List _xs;

  @override
  int get outputs => bias.length;

  @override
  void apply(List<double> x, Float64List out) {
    for (var i = 0; i < inputs; i++) {
      _x[i] = x[i];
    }
    final x4 = _x4;
    final w = _weight;
    final lanes = _lanes;
    for (var o = 0; o < bias.length; o++) {
      var acc = Float32x4.zero();
      final row = o * lanes;
      for (var i = 0; i < lanes; i++) {
        acc += w[row + i] * x4[i];
      }
      out[o] = bias[o] + acc.x + acc.y + acc.z + acc.w;
    }
  }

  /// [apply] of the first [n] of [xs] into [outs], four at a time: each
  /// weight vector is loaded once for the four. Every sum runs in the same
  /// order as in [apply], so the outputs are bit for bit the same.
  @override
  void applyAll(List<Float64List> xs, List<Float64List> outs, int n) {
    final lanes = _lanes;
    final x4 = Float32x4List.view(_xs.buffer);
    final w = _weight;
    var t = 0;
    for (; t + 4 <= n; t += 4) {
      for (var k = 0; k < 4; k++) {
        final x = xs[t + k];
        final base = k * lanes * 4;
        for (var i = 0; i < inputs; i++) {
          _xs[base + i] = x[i];
        }
      }
      final o0 = outs[t];
      final o1 = outs[t + 1];
      final o2 = outs[t + 2];
      final o3 = outs[t + 3];
      for (var o = 0; o < bias.length; o++) {
        var a0 = Float32x4.zero();
        var a1 = Float32x4.zero();
        var a2 = Float32x4.zero();
        var a3 = Float32x4.zero();
        final row = o * lanes;
        for (var i = 0; i < lanes; i++) {
          final wv = w[row + i];
          a0 += wv * x4[i];
          a1 += wv * x4[lanes + i];
          a2 += wv * x4[2 * lanes + i];
          a3 += wv * x4[3 * lanes + i];
        }
        final b = bias[o];
        o0[o] = b + a0.x + a0.y + a0.z + a0.w;
        o1[o] = b + a1.x + a1.y + a1.z + a1.w;
        o2[o] = b + a2.x + a2.y + a2.z + a2.w;
        o3[o] = b + a3.x + a3.y + a3.z + a3.w;
      }
    }
    for (; t < n; t++) {
      apply(xs[t], outs[t]);
    }
  }
}

/// [_Linear] in float64, for the web: the same four-input blocking as
/// [_SimdLinear], each sum in the order of [apply].
class _Float64Linear implements _Linear {
  final Float64List _weight;
  final Float64List bias;
  final int inputs;

  _Float64Linear(this._weight, this.bias, this.inputs);

  @override
  int get outputs => bias.length;

  @override
  void apply(List<double> x, Float64List out) {
    final w = _weight;
    for (var o = 0; o < bias.length; o++) {
      final row = o * inputs;
      var acc = 0.0;
      for (var i = 0; i < inputs; i++) {
        acc += w[row + i] * x[i];
      }
      out[o] = bias[o] + acc;
    }
  }

  @override
  void applyAll(List<Float64List> xs, List<Float64List> outs, int n) {
    final w = _weight;
    var t = 0;
    for (; t + 4 <= n; t += 4) {
      final x0 = xs[t];
      final x1 = xs[t + 1];
      final x2 = xs[t + 2];
      final x3 = xs[t + 3];
      final o0 = outs[t];
      final o1 = outs[t + 1];
      final o2 = outs[t + 2];
      final o3 = outs[t + 3];
      for (var o = 0; o < bias.length; o++) {
        final row = o * inputs;
        var a0 = 0.0;
        var a1 = 0.0;
        var a2 = 0.0;
        var a3 = 0.0;
        for (var i = 0; i < inputs; i++) {
          final wv = w[row + i];
          a0 += wv * x0[i];
          a1 += wv * x1[i];
          a2 += wv * x2[i];
          a3 += wv * x3[i];
        }
        final b = bias[o];
        o0[o] = b + a0;
        o1[o] = b + a1;
        o2[o] = b + a2;
        o3[o] = b + a3;
      }
    }
    for (; t < n; t++) {
      apply(xs[t], outs[t]);
    }
  }
}

class _Norm {
  final Float64List weight;
  final Float64List bias;

  _Norm(this.weight, this.bias);

  void apply(Float64List x, Float64List out) {
    final n = x.length;
    var mean = 0.0;
    for (var i = 0; i < n; i++) {
      mean += x[i];
    }
    mean /= n;
    var variance = 0.0;
    for (var i = 0; i < n; i++) {
      final d = x[i] - mean;
      variance += d * d;
    }
    final inv = 1 / sqrt(variance / n + 1e-5);
    for (var i = 0; i < n; i++) {
      out[i] = (x[i] - mean) * inv * weight[i] + bias[i];
    }
  }

  /// [x] normed into a new vector of [length].
  Float64List applied(Float64List x, int length) {
    final out = Float64List(length);
    apply(x, out);
    return out;
  }
}

/// Runs a transformer's encoder layers on the tokens of one position (the
/// Dart layers, or the headless runner's native kernel).
abstract interface class TokenEncoder {
  /// Updates the tokens [x] in place; unless [allTokens], the last layer
  /// updates token 0 only (all the value head reads).
  void encode(List<Float64List> x, {required bool allTokens});

  /// [encode] of every position of [positions] (each its tokens), as one
  /// batch where the backend gains from it.
  void encodeAll(List<List<Float64List>> positions, {required bool allTokens});
}

/// Builds the [TokenEncoder] of the encoder layers in [file] (tensors
/// `${prefix}encoder.layers.N.*`).
typedef TokenEncoderFactory = TokenEncoder Function(
  Safetensors file,
  String prefix, {
  required int dim,
  required int heads,
  required int layers,
});

/// The encoder layers in [file] as Dart code (the default
/// [TokenEncoderFactory]; the web and the app): float32 SIMD natively,
/// float64 on the web unless [simd] says otherwise.
TokenEncoder dartTokenEncoder(
  Safetensors file,
  String prefix, {
  required int dim,
  required int heads,
  required int layers,
  bool simd = _simdByDefault,
}) {
  _Linear linear(String name, int outputs, int inputs) => _Linear(
    file.tensor('$prefix$name.weight', [outputs, inputs]),
    file.tensor('$prefix$name.bias', [outputs]),
    inputs,
    simd: simd,
  );
  _Norm norm(String name) => _Norm(
    file.tensor('$prefix$name.weight', [dim]),
    file.tensor('$prefix$name.bias', [dim]),
  );
  return _DartEncoder(heads, [
    for (var i = 0; i < layers; i++)
      _Layer(
        norm1: norm('encoder.layers.$i.norm1'),
        qkv: _Linear(
          file.tensor('${prefix}encoder.layers.$i.self_attn.in_proj_weight', [
            3 * dim,
            dim,
          ]),
          file.tensor('${prefix}encoder.layers.$i.self_attn.in_proj_bias', [
            3 * dim,
          ]),
          dim,
          simd: simd,
        ),
        out: linear('encoder.layers.$i.self_attn.out_proj', dim, dim),
        norm2: norm('encoder.layers.$i.norm2'),
        up: linear('encoder.layers.$i.linear1', 2 * dim, dim),
        down: linear('encoder.layers.$i.linear2', dim, 2 * dim),
      ),
  ]);
}

class _DartEncoder implements TokenEncoder {
  final int heads;
  final List<_Layer> layers;

  _DartEncoder(this.heads, this.layers);

  @override
  void encode(List<Float64List> x, {required bool allTokens}) {
    for (var i = 0; i < layers.length; i++) {
      layers[i].apply(x, heads, last: !allTokens && i == layers.length - 1);
    }
  }

  @override
  void encodeAll(List<List<Float64List>> positions, {required bool allTokens}) {
    for (final x in positions) {
      encode(x, allTokens: allTokens);
    }
  }
}

/// A pre-norm encoder layer: attention then feed-forward, each added to
/// its input.
class _Layer {
  final _Norm norm1;
  final _Linear qkv;
  final _Linear out;
  final _Norm norm2;
  final _Linear up;
  final _Linear down;

  _Layer({
    required this.norm1,
    required this.qkv,
    required this.out,
    required this.norm2,
    required this.up,
    required this.down,
  });

  /// Update the tokens [x] in place; with [last] only token 0.
  void apply(List<Float64List> x, int heads, {required bool last}) {
    final n = x.length;
    final dim = x[0].length;
    final width = dim ~/ heads;
    final normedAll = [for (var t = 0; t < n; t++) Float64List(dim)];
    final projected = [for (var t = 0; t < n; t++) Float64List(3 * dim)];
    for (var t = 0; t < n; t++) {
      norm1.apply(x[t], normedAll[t]);
    }
    qkv.applyAll(normedAll, projected, n);
    final queries = last ? 1 : n;
    final weights = Float64List(n);
    final scaling = 1 / sqrt(width);
    final updated = <Float64List>[];
    final attendedAll = [for (var t = 0; t < queries; t++) Float64List(dim)];
    for (var t = 0; t < queries; t++) {
      final attended = attendedAll[t];
      final q = projected[t];
      for (var head = 0; head < heads; head++) {
        final from = head * width;
        var top = double.negativeInfinity;
        for (var u = 0; u < n; u++) {
          final k = projected[u];
          var dot = 0.0;
          for (var d = 0; d < width; d++) {
            dot += q[from + d] * k[dim + from + d];
          }
          weights[u] = dot * scaling;
          top = max(top, weights[u]);
        }
        var z = 0.0;
        for (var u = 0; u < n; u++) {
          z += weights[u] = exp(weights[u] - top);
        }
        for (var d = 0; d < width; d++) {
          var v = 0.0;
          for (var u = 0; u < n; u++) {
            v += weights[u] * projected[u][2 * dim + from + d];
          }
          attended[from + d] = v / z;
        }
      }
    }
    final deltas = [for (var t = 0; t < queries; t++) Float64List(dim)];
    out.applyAll(attendedAll, deltas, queries);
    for (var t = 0; t < queries; t++) {
      final y = Float64List(dim);
      for (var d = 0; d < dim; d++) {
        y[d] = x[t][d] + deltas[t][d];
      }
      updated.add(y);
      norm2.apply(y, normedAll[t]);
    }
    final hiddens = [for (var t = 0; t < queries; t++) Float64List(2 * dim)];
    up.applyAll(normedAll, hiddens, queries);
    for (var t = 0; t < queries; t++) {
      final hidden = hiddens[t];
      for (var i = 0; i < hidden.length; i++) {
        hidden[i] = max(0, hidden[i]);
      }
    }
    down.applyAll(hiddens, deltas, queries);
    for (var t = 0; t < queries; t++) {
      final y = updated[t];
      for (var d = 0; d < dim; d++) {
        x[t][d] = y[d] + deltas[t][d];
      }
    }
  }
}
