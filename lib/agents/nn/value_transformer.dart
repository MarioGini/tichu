import 'dart:math';
import 'dart:typed_data';

import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/linear.dart';
import 'package:tichu/agents/nn/safetensors.dart';
import 'package:tichu/agents/nn/simd_encoder.dart';
import 'package:tichu/agents/table_relationships.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// Rank-token value transformer (`rl/value/value_transformer.py` with
/// `rank_tokens`, exported by `rl/value/value_export.py`): the round outcome from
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
  final SparseLinear _holders;
  final Float64List _seat;
  final SparseLinear _structure;
  final SparseLinear _public;
  final LayerNorm _norm;
  final Linear _head0;
  final Linear _head2;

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
  /// the Dart layers). [simd]: its Dart layers in float32 SIMD or float64
  /// (default: by platform, float64 on the web; see [Linear]). It is not
  /// `BotConfig.simdInference`, the play net's choice.
  factory ValueTransformer.fromSafetensorsBytes(
    Uint8List bytes, {
    TokenEncoderFactory? encoder,
    bool simd = simdByDefault,
  }) {
    final file = Safetensors.parse(bytes);
    if (file.meta('kind') != 'value_transformer') {
      throw const FormatException('not a value transformer');
    }
    return ValueTransformer.read(file, encoder: encoder, simd: simd);
  }

  /// The trunk and value head in [file], their tensors named with [prefix]
  /// (a play net's trunk: `trunk.`); [encoder] runs the encoder layers
  /// (null: the Dart layers); [simd] as in [ValueTransformer.fromSafetensorsBytes].
  factory ValueTransformer.read(
    Safetensors file, {
    String prefix = '',
    TokenEncoderFactory? encoder,
    bool simd = simdByDefault,
  }) {
    if (file.meta('tokens') != 'rank') {
      throw const FormatException('not a rank-token transformer');
    }
    final dim = int.parse(file.meta('dim'));
    final heads = int.parse(file.meta('heads'));
    final layers = int.parse(file.meta('layers'));
    final context = file.meta('context') == 'true';
    final factored = file.meta('head') == 'factored';
    Linear linear(String name, int outputs, int inputs) => Linear(
      file.tensor('$prefix$name.weight', [outputs, inputs]),
      file.tensor('$prefix$name.bias', [outputs]),
      inputs,
      simd: simd,
    );
    LayerNorm norm(String name) => LayerNorm(
      file.tensor('$prefix$name.weight', [dim]),
      file.tensor('$prefix$name.bias', [dim]),
    );
    SparseLinear embedding(String name, int inputs) => SparseLinear(
      file.tensor('$prefix$name.weight', [dim, inputs]),
      file.tensor('$prefix$name.bias', [dim]),
      inputs,
      simd: simd,
    );
    return ValueTransformer._(
      dim,
      heads,
      context,
      factored,
      double.parse(file.meta('scale')),
      encoder == null
          ? dartTokenEncoder(
              file,
              prefix,
              dim: dim,
              heads: heads,
              layers: layers,
              simd: simd,
            )
          : encoder(file, prefix, dim: dim, heads: heads, layers: layers),
      file.tensor('${prefix}rank.weight', [_ranks + 1, dim]),
      embedding('holders', _suits * _locations),
      file.tensor('${prefix}seat.weight', [4, dim]),
      embedding('structure', handStructureCount),
      embedding('public', _publicCount + (context ? endgameContextCount : 0)),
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
    return headAll([for (final x in tokens) _norm.applied(x[0], dim)]);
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
  Float64List head(Float64List y0) => headAll([y0]).single;

  /// [head] of every state of [ys], as one batch ([Linear.applyAll]: bit
  /// for bit the same).
  List<Float64List> headAll(List<Float64List> ys) {
    final n = ys.length;
    final hidden = [for (var t = 0; t < n; t++) Float64List(dim)];
    _head0.applyAll(ys, hidden, n);
    for (final h in hidden) {
      for (var d = 0; d < dim; d++) {
        h[d] = max(0, h[d]);
      }
    }
    final out = [for (var t = 0; t < n; t++) Float64List(_head2.outputs)];
    _head2.applyAll(hidden, out, n);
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

  /// P(relative seat goes out first) for self, left, partner, right.
  ///
  /// A double victory's first out is split between the two partners in
  /// proportion to their chances of going out first in the other outcomes
  /// (evenly when those are zero): the stronger hand, a caller's above all,
  /// usually leads the double victory, and an even split underrates a
  /// caller's chance (held out: 0.56 against 0.67 actual, 0.65 split so).
  List<double> get firstOut {
    final p = List<double>.filled(4, 0);
    for (var c = 2; c < outcomeClasses; c++) {
      p[(c - 2) ~/ 4] += probability[c];
    }
    void split(double doubleVictory, int a, int b) {
      final sum = p[a] + p[b];
      final share = sum > 0 ? p[a] / sum : 0.5;
      p[a] += doubleVictory * share;
      p[b] += doubleVictory * (1 - share);
    }

    split(probability[0], 0, 2);
    split(probability[1], 1, 3);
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
  final counts = _structureCounts..fillRange(0, _ranks, 0);
  for (var suit = 0; suit < _suits; suit++) {
    for (var r = 0; r < _ranks; r++) {
      counts[r] += hand[suit * _ranks + r];
    }
  }
  final phoenix = hand[_phoenix];
  // The Mah Jong counts as rank 1 in a straight.
  final ranks = _structureRanks;
  ranks[0] = hand[_mahjong];
  for (var r = 0; r < _ranks; r++) {
    ranks[r + 1] = _flag(counts[r] > 0);
  }
  final through = _runsThrough(ranks);
  var flush = 0.0;
  for (var suit = 0; suit < _suits; suit++) {
    flush = max(flush, _longestRun(hand, suit * _ranks, (suit + 1) * _ranks));
  }
  final pairs = _structurePairs;
  var pairCount = 0.0;
  var singles = 0.0;
  var top = 0.0;
  var triples = 0.0;
  var quads = 0.0;
  for (var r = 0; r < _ranks; r++) {
    pairs[r] = _flag(counts[r] >= 2);
    pairCount += pairs[r];
    if (counts[r] == 1 && through[r + 1] < _straight) singles++;
    if (counts[r] > 0) top = r + 2.0;
    if (counts[r] >= 3) triples++;
    if (counts[r] == 4) quads++;
  }
  if (through[0] < _straight) singles += hand[_mahjong];
  singles += hand[_dog] + hand[_dragon];
  var cards = 0.0;
  for (var c = 0; c < _cards; c++) {
    cards += hand[c];
  }
  final out = Float64List(handStructureCount);
  var at = 0;
  for (var r = 0; r < _ranks; r++) {
    out[at++] = counts[r] / 4;
  }
  for (var c = _specials; c < _cards; c++) {
    out[at++] = hand[c];
  }
  out[at++] = cards / 14;
  out[at++] = pairCount / 7;
  out[at++] = triples / 4;
  out[at++] = quads;
  out[at++] = _flag(flush >= _straight);
  out[at++] = _longestRunWithWild(ranks, phoenix) / 14;
  out[at++] = _longestRun(pairs, 0, _ranks) / 7;
  out[at++] = _flag(triples > 0 && pairCount >= 2);
  out[at++] = singles / 14;
  out[at++] = (counts[12] + phoenix + hand[_dragon]) / 6;
  out[at++] = top / 14;
  return out;
}

/// [handStructure]'s scratch: rank counts, ranks present (index 0 = the
/// Mah Jong), pairs present, and the runs through each rank.
final Float64List _structureCounts = Float64List(_ranks);
final Float64List _structureRanks = Float64List(_ranks + 1);
final Float64List _structurePairs = Float64List(_ranks);
final Float64List _structureForward = Float64List(_ranks + 1);
final Float64List _structureThrough = Float64List(_ranks + 1);

double _flag(bool b) => b ? 1 : 0;

/// The longest run of [present] in `from..to - 1`.
double _longestRun(List<double> present, int from, int to) {
  var run = 0.0;
  var best = 0.0;
  for (var i = from; i < to; i++) {
    run = (run + 1) * present[i];
    best = max(best, run);
  }
  return best;
}

/// The length of the run through each rank of [present] (0 where absent),
/// in [_structureThrough].
Float64List _runsThrough(Float64List present) {
  final n = present.length;
  final fwd = _structureForward;
  final through = _structureThrough;
  var run = 0.0;
  for (var i = 0; i < n; i++) {
    fwd[i] = run = (run + 1) * present[i];
  }
  run = 0;
  for (var i = n - 1; i >= 0; i--) {
    final bwd = run = (run + 1) * present[i];
    through[i] = max(0, fwd[i] + bwd - 1) * present[i];
  }
  return through;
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

/// A linear layer (`out = weight * x + bias`) stored transposed, so
/// that each nonzero input adds its column: the inputs are mostly zeros
/// (the holders one-hot, 4 of 20), which skips most of a dense product.
/// The columns add in float32 lanes of 4 with `simd` (natively; [Linear]
/// explains the web's float64).
class SparseLinear {
  final Float64List bias;
  final int inputs;

  /// inputs x outputs, in float64 (without `simd`) or float32 lanes.
  final Float64List _columns;
  final Float32x4List _lanes;
  final Float32x4List _sum;

  factory SparseLinear(
    Float64List weight,
    Float64List bias,
    int inputs, {
    required bool simd,
  }) {
    final outputs = bias.length;
    final lanes = simd && outputs % 4 == 0;
    final columns = Float64List(lanes ? 0 : inputs * outputs);
    final packed = Float32x4List(lanes ? inputs * outputs ~/ 4 : 0);
    final flat = Float32List.view(packed.buffer);
    for (var o = 0; o < outputs; o++) {
      for (var i = 0; i < inputs; i++) {
        if (lanes) {
          flat[i * outputs + o] = weight[o * inputs + i];
        } else {
          columns[i * outputs + o] = weight[o * inputs + i];
        }
      }
    }
    return SparseLinear._(
      bias,
      inputs,
      columns,
      packed,
      Float32x4List(lanes ? outputs ~/ 4 : 0),
    );
  }

  SparseLinear._(this.bias, this.inputs, this._columns, this._lanes, this._sum);

  void apply(List<double> x, Float64List out) {
    final outputs = bias.length;
    if (_sum.isEmpty) {
      final columns = _columns;
      for (var o = 0; o < outputs; o++) {
        out[o] = bias[o];
      }
      for (var i = 0; i < inputs; i++) {
        final v = x[i];
        if (v == 0) continue;
        final from = i * outputs;
        for (var o = 0; o < outputs; o++) {
          out[o] += v * columns[from + o];
        }
      }
      return;
    }
    final sum = _sum;
    final lanes = sum.length;
    final columns = _lanes;
    for (var j = 0; j < lanes; j++) {
      sum[j] = Float32x4.zero();
    }
    for (var i = 0; i < inputs; i++) {
      final v = x[i];
      if (v == 0) continue;
      final splat = Float32x4.splat(v);
      final from = i * lanes;
      for (var j = 0; j < lanes; j++) {
        sum[j] += splat * columns[from + j];
      }
    }
    for (var j = 0; j < lanes; j++) {
      final v = sum[j];
      out[4 * j] = bias[4 * j] + v.x;
      out[4 * j + 1] = bias[4 * j + 1] + v.y;
      out[4 * j + 2] = bias[4 * j + 2] + v.z;
      out[4 * j + 3] = bias[4 * j + 3] + v.w;
    }
  }
}

/// Layer normalisation of one vector.
class LayerNorm {
  final Float64List weight;
  final Float64List bias;

  LayerNorm(this.weight, this.bias);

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
/// [TokenEncoderFactory]; the web and the app): float32 SIMD natively
/// ([SimdTokenEncoder] where the net fits its lanes), float64 on the web
/// unless [simd] says otherwise.
TokenEncoder dartTokenEncoder(
  Safetensors file,
  String prefix, {
  required int dim,
  required int heads,
  required int layers,
  bool simd = simdByDefault,
}) {
  if (simd && SimdTokenEncoder.fits(dim, heads)) {
    return SimdTokenEncoder.read(
      file,
      prefix,
      dim: dim,
      heads: heads,
      layers: layers,
    );
  }
  Linear linear(String name, int outputs, int inputs) => Linear(
    file.tensor('$prefix$name.weight', [outputs, inputs]),
    file.tensor('$prefix$name.bias', [outputs]),
    inputs,
    simd: simd,
  );
  LayerNorm norm(String name) => LayerNorm(
    file.tensor('$prefix$name.weight', [dim]),
    file.tensor('$prefix$name.bias', [dim]),
  );
  return _DartEncoder(heads, [
    for (var i = 0; i < layers; i++)
      _Layer(
        norm1: norm('encoder.layers.$i.norm1'),
        qkv: Linear(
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
  final LayerNorm norm1;
  final Linear qkv;
  final Linear out;
  final LayerNorm norm2;
  final Linear up;
  final Linear down;

  _Layer({
    required this.norm1,
    required this.qkv,
    required this.out,
    required this.norm2,
    required this.up,
    required this.down,
  });

  // Scratch rows, kept between calls (every one is written before it is
  // read; the encoder runs one position at a time).
  final _normed = <Float64List>[];
  final _projected = <Float64List>[];
  final _attended = <Float64List>[];
  final _deltas = <Float64List>[];
  final _updated = <Float64List>[];
  final _hiddens = <Float64List>[];
  Float64List _weights = Float64List(0);

  /// [pool] grown to [n] rows of [width].
  static List<Float64List> _rows(List<Float64List> pool, int n, int width) {
    while (pool.length < n) {
      pool.add(Float64List(width));
    }
    return pool;
  }

  /// Update the tokens [x] in place; with [last] only token 0.
  void apply(List<Float64List> x, int heads, {required bool last}) {
    final n = x.length;
    final dim = x[0].length;
    final width = dim ~/ heads;
    final normedAll = _rows(_normed, n, dim);
    final projected = _rows(_projected, n, 3 * dim);
    for (var t = 0; t < n; t++) {
      norm1.apply(x[t], normedAll[t]);
    }
    qkv.applyAll(normedAll, projected, n);
    final queries = last ? 1 : n;
    if (_weights.length < n) _weights = Float64List(n);
    final weights = _weights;
    final scaling = 1 / sqrt(width);
    final updated = _rows(_updated, queries, dim);
    final attendedAll = _rows(_attended, queries, dim);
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
    final deltas = _rows(_deltas, queries, dim);
    out.applyAll(attendedAll, deltas, queries);
    for (var t = 0; t < queries; t++) {
      final y = updated[t];
      for (var d = 0; d < dim; d++) {
        y[d] = x[t][d] + deltas[t][d];
      }
      norm2.apply(y, normedAll[t]);
    }
    final hiddens = _rows(_hiddens, queries, 2 * dim);
    up.applyAll(normedAll, hiddens, queries);
    for (var t = 0; t < queries; t++) {
      final hidden = hiddens[t];
      for (var i = 0; i < 2 * dim; i++) {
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
