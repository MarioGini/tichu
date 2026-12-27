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
    if (file.meta('tokens') != 'rank') {
      throw const FormatException('not a rank-token transformer');
    }
    final dim = int.parse(file.meta('dim'));
    final heads = int.parse(file.meta('heads'));
    final layers = int.parse(file.meta('layers'));
    final context = file.meta('context') == 'true';
    final factored = file.meta('head') == 'factored';
    Linear linear(String name, int outputs, int inputs) => Linear(
      file.tensor('$name.weight', [outputs, inputs]),
      file.tensor('$name.bias', [outputs]),
      inputs,
      simd: simd,
    );
    LayerNorm norm(String name) => LayerNorm(
      file.tensor('$name.weight', [dim]),
      file.tensor('$name.bias', [dim]),
    );
    SparseLinear embedding(String name, int inputs) => SparseLinear(
      file.tensor('$name.weight', [dim, inputs]),
      file.tensor('$name.bias', [dim]),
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
              '',
              dim: dim,
              heads: heads,
              layers: layers,
              simd: simd,
            )
          : encoder(file, '', dim: dim, heads: heads, layers: layers),
      file.tensor('rank.weight', [_ranks + 1, dim]),
      embedding('holders', _suits * _locations),
      file.tensor('seat.weight', [4, dim]),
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
  List<RoundOutcome> estimateAll(List<(GameSnapshot, String)> positions) {
    _encodePositions(positions);
    return [for (var i = 0; i < positions.length; i++) outcome(_heads[i])];
  }

  /// [estimateAll] without new lists: [read] gets each position's index and
  /// outcome, which is valid only within that call.
  void readEstimates(
    List<(GameSnapshot, String)> positions,
    void Function(int i, RoundOutcome outcome) read,
  ) {
    _encodePositions(positions);
    for (var i = 0; i < positions.length; i++) {
      read(i, factored ? _fill(_heads[i], _outcome) : outcome(_heads[i]));
    }
  }

  final RoundOutcome _outcome = RoundOutcome(
    Float64List(outcomeClasses),
    Float64List(outcomeClasses),
  );

  /// The head's outputs for [positions] in [_heads].
  void _encodePositions(List<(GameSnapshot, String)> positions) {
    final n = positions.length;
    _growPool(n);
    for (var i = 0; i < n; i++) {
      final (snapshot, id) = positions[i];
      final s = FeatureEncoder(
        snapshot: snapshot,
        playerId: id,
        stateBuffer: _leafState,
      ).valueStateFeatures();
      _writeTokens(s, _holdersOf(snapshot, id, _leafHolders), _pool[i]);
    }
    _run(n);
  }

  /// The head's raw outputs for state features [s] and holders [h].
  Float64List outputs(Float64List s, Int32List h) =>
      outputsAll([(s, h)]).single;

  /// [outputs] of every (s, h) of [inputs], the encoder run as one batch.
  List<Float64List> outputsAll(List<(Float64List, Int32List)> inputs) {
    _growPool(inputs.length);
    for (final (i, (s, h)) in inputs.indexed) {
      _writeTokens(s, h, _pool[i]);
    }
    _run(inputs.length);
    return [
      for (var i = 0; i < inputs.length; i++) Float64List.fromList(_heads[i]),
    ];
  }

  /// The embedded tokens of a batch, kept between calls: a search asks for
  /// the values of thousands of leaves, and each batch writes them anew.
  final List<List<Float64List>> _pool = [];
  final List<List<Float64List>> _batch = [];
  final List<Float64List> _normed = [];
  final List<Float64List> _hidden = [];
  final List<Float64List> _heads = [];
  final Float64List _leafState = Float64List(stateFeatureCount);
  final Int32List _leafHolders = Int32List(_cards);

  // Scratch of [_writeTokens].
  final List<Float64List> _hands = [
    for (var k = 0; k < 4; k++) Float64List(_cards),
  ];

  /// Copied over a hand to clear it (`fillRange` is slow natively).
  final Float64List _noCards = Float64List(_cards);
  final Int32List _where = Int32List(_cards);
  final Int32List _held = Int32List(_suits);
  final Float64List _structureInputs = Float64List(handStructureCount);
  late final Float64List _publicInputs = Float64List(_public.inputs);

  void _growPool(int n) {
    while (_pool.length < n) {
      _pool.add([for (var t = 0; t < _tokens; t++) Float64List(dim)]);
      _normed.add(Float64List(dim));
      _hidden.add(Float64List(dim));
      _heads.add(Float64List(_head2.outputs));
    }
  }

  /// The head's outputs for the first [n] positions of [_pool], in [_heads].
  void _run(int n) {
    _batch
      ..clear()
      ..addAll(_pool.take(n));
    _encoder.encodeAll(_batch, allTokens: false);
    for (var i = 0; i < n; i++) {
      _norm.apply(_pool[i][0], _normed[i]);
    }
    _head0.applyAll(_normed, _hidden, n);
    for (var t = 0; t < n; t++) {
      _relu(_hidden[t]);
    }
    _head2.applyAll(_hidden, _heads, n);
  }

  /// Writes the tokens before the encoder of state features [s] and holders
  /// [h] into [x]: the public token (trick, seats, self, the settlement of
  /// the hands and the endgame context), the seats' hand structures (me,
  /// left, partner, right) and where each card is.
  void _writeTokens(Float64List s, Int32List h, List<Float64List> x) {
    final hands = _hands;
    final where = _where;
    for (var k = 1; k < 4; k++) {
      hands[k].setRange(0, _cards, _noCards);
    }
    for (var c = 0; c < _cards; c++) {
      hands[0][c] = s[c];
      final holder = h[c];
      if (holder >= 0) hands[1 + holder][c] = 1;
      where[c] = holder >= 0
          ? 1 + holder
          : s[c] > 0
          ? 0
          : _locations - 1;
    }

    final inputs = _publicInputs;
    var at = 0;
    for (var i = 0; i < 20; i++) {
      inputs[at++] = s[_trick + i];
    }
    for (var i = 0; i < 27; i++) {
      inputs[at++] = s[_seats + i];
    }
    for (var i = 0; i < 15; i++) {
      inputs[at++] = s[_self + i];
    }
    _writeSettlement(s, hands, inputs, at);
    at += settlementCount;
    if (context) _writeEndgameContext(s, inputs, at);
    _public.apply(inputs, x[0]);

    for (var k = 0; k < 4; k++) {
      _writeHandStructure(hands[k], _structureInputs);
      final token = x[1 + k];
      _structure.apply(_structureInputs, token);
      _addRow(token, _seat, k);
    }
    // A card token's inputs are one-hot per card: suit * 5 + location (mine,
    // left, partner, right, played).
    final held = _held;
    for (var r = 0; r <= _ranks; r++) {
      for (var suit = 0; suit < _suits; suit++) {
        final slot = r < _ranks ? suit * _ranks + r : _specials + suit;
        held[suit] = suit * _locations + where[slot];
      }
      final token = x[5 + r];
      _holders.applyOnes(held, token);
      _addRow(token, _rank, r);
    }
  }

  /// Adds row [row] of [rows] to [token]. Never inlined: the
  /// callers take the token out of a list of lists, and on such a local the
  /// native compiler boxes every number read or written.
  @pragma('vm:never-inline')
  @pragma('vm:unsafe:no-bounds-checks')
  static void _addRow(Float64List token, Float64List rows, int row) {
    final n = token.length;
    final at = row * n;
    // The loop skips bounds checks.
    RangeError.checkValidRange(at, at + n, rows.length);
    for (var d = 0; d < n; d++) {
      token[d] += rows[at + d];
    }
  }

  /// Sets the negative numbers of [h] to 0; never inlined for the reason of
  /// [_addRow].
  @pragma('vm:never-inline')
  static void _relu(Float64List h) {
    for (var d = 0; d < h.length; d++) {
      if (h[d] < 0) h[d] = 0;
    }
  }

  /// The outcome of [outputs]: class probabilities and the expected
  /// difference per class (points, the player's team minus the other).
  RoundOutcome outcome(Float64List outputs) {
    if (!factored) {
      return RoundOutcome.scalar(outputs[0] * scale);
    }
    return _fill(
      outputs,
      RoundOutcome(Float64List(outcomeClasses), Float64List(outcomeClasses)),
    );
  }

  /// [outcome] of the factored head's [outputs], written into [to].
  RoundOutcome _fill(Float64List outputs, RoundOutcome to) {
    var top = outputs[0];
    for (var c = 1; c < outcomeClasses; c++) {
      if (outputs[c] > top) top = outputs[c];
    }
    final p = to.probability;
    var z = 0.0;
    for (var c = 0; c < outcomeClasses; c++) {
      z += p[c] = exp(outputs[c] - top);
    }
    final diff = to.difference;
    for (var c = 0; c < outcomeClasses; c++) {
      p[c] /= z;
      diff[c] = outputs[outcomeClasses + c] * scale;
    }
    diff[0] = doubleVictoryPoints;
    diff[1] = -doubleVictoryPoints;
    return to;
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
  Float64List get firstOut => writeFirstOut(Float64List(4));

  /// [firstOut] into [p].
  Float64List writeFirstOut(Float64List p) {
    p.fillRange(0, 4, 0);
    for (var c = 2; c < outcomeClasses; c++) {
      p[(c - 2) ~/ 4] += probability[c];
    }
    _split(p, probability[0], 0, 2);
    _split(p, probability[1], 1, 3);
    return p;
  }

  static void _split(Float64List p, double doubleVictory, int a, int b) {
    final sum = p[a] + p[b];
    final share = sum > 0 ? p[a] / sum : 0.5;
    p[a] += doubleVictory * share;
    p[b] += doubleVictory * (1 - share);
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

/// Features per hand of its structure, of the settlement and of the endgame
/// context.
const int handStructureCount = 28;
const int settlementCount = 19;
const int endgameContextCount = 10;

/// The transformer's inputs for [playerId] in [snapshot]: the state
/// features and who holds each card slot (-1 the player or nobody, 0 left
/// opponent, 1 partner, 2 right opponent).
(Float64List, Int32List) encodeTransformerInputs(
  GameSnapshot snapshot,
  String playerId,
) {
  final h = _holdersOf(snapshot, playerId, Int32List(CardKnowledge.slotCount));
  return (encodeStateFeatures(snapshot: snapshot, playerId: playerId), h);
}

/// Who holds each card slot, into [h] ([encodeTransformerInputs]).
Int32List _holdersOf(GameSnapshot snapshot, String playerId, Int32List h) {
  h.fillRange(0, h.length, -1);
  final players = snapshot.players;
  final mySeat = TableRelationships(snapshot, playerId).mySeat;
  for (var p = 0; p < players.length; p++) {
    final player = players[p];
    if (player.seat == mySeat) continue;
    final cards = snapshot.hands[player.id] ?? const <Card>[];
    final k = (player.seat - mySeat + 4) % 4 - 1;
    for (var i = 0; i < cards.length; i++) {
      final slot = cardSlot(cards[i]);
      if (slot >= 0) h[slot] = k;
    }
  }
  return h;
}

/// `value_inputs.hand_structure` of one hand (56-slot bitmap) into [out].
void _writeHandStructure(Float64List hand, Float64List out) {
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
    final run = _longestRun(hand, suit * _ranks, (suit + 1) * _ranks);
    if (run > flush) flush = run;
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
}

/// [_writeHandStructure]'s scratch: rank counts, ranks present (index 0 = the
/// Mah Jong), pairs present, and the runs through each rank.
final Float64List _structureCounts = Float64List(_ranks);
final Float64List _structureRanks = Float64List(_ranks + 1);
final Float64List _structurePairs = Float64List(_ranks);
final Float64List _structureForward = Float64List(_ranks + 1);
final Float64List _structureThrough = Float64List(_ranks + 1);

double _flag(bool b) => b ? 1 : 0;

/// The longest run of [present] in `from..to - 1`.
double _longestRun(Float64List present, int from, int to) {
  var run = 0.0;
  var best = 0.0;
  for (var i = from; i < to; i++) {
    run = (run + 1) * present[i];
    if (run > best) best = run;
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
    final length = fwd[i] + bwd - 1;
    through[i] = (length > 0 ? length : 0.0) * present[i];
  }
  return through;
}

double _longestRunWithWild(Float64List present, double wild) {
  var plain = 0.0;
  var filled = 0.0;
  var best = 0.0;
  for (var i = 0; i < present.length; i++) {
    final p = present[i];
    filled = p > 0 ? filled + 1 : (plain + 1) * wild;
    plain = (plain + 1) * p;
    if (plain > best) best = plain;
    if (filled > best) best = filled;
  }
  return best;
}

/// The card points of every slot.
final Float64List _cardPoints = Float64List.fromList([
  for (var suit = 0; suit < _suits; suit++)
    for (var rank = 2; rank < 2 + _ranks; rank++)
      switch (rank) {
        5 => 5,
        10 || 13 => 10,
        _ => 0,
      },
  0, // Mah Jong
  0, // Dog
  -25, // Phoenix
  25, // Dragon
]);

/// Scratch of [_writeSettlement] and [_writeEndgameContext], by relative seat.
final Float64List _won = Float64List(4);
final Float64List _out = Float64List(4);
final Float64List _first = Float64List(4);
final Float64List _inHand = Float64List(4);
final Float64List _active = Float64List(4);

/// The players who are out in [s], into [_out].
void _readOut(Float64List s) {
  _out[0] = 0;
  for (var k = 0; k < 3; k++) {
    _out[1 + k] = s[_seats + 9 * k + 3];
  }
}

/// `value_inputs.settlement`: the round's scoring applied to what is known,
/// into [to] from [at].
void _writeSettlement(
  Float64List s,
  List<Float64List> hands,
  Float64List to,
  int at,
) {
  _readOut(s);
  _won[0] = s[_self + 4];
  _first[0] = 0;
  for (var k = 0; k < 3; k++) {
    _won[1 + k] = s[_seats + 9 * k + 7];
    _first[1 + k] = s[_seats + 9 * k + 4];
  }
  for (var i = 0; i < 4; i++) {
    final hand = hands[i];
    var points = 0.0;
    for (var c = 0; c < _cards; c++) {
      points += hand[c] * _cardPoints[c];
    }
    _inHand[i] = points / 100;
  }
  var firstKnown = 0.0;
  var firstTeam = 0.0;
  var total = 0.0;
  var wonUs = 0.0;
  var wonThem = 0.0;
  for (var i = 0; i < 4; i++) {
    final us = i.isEven ? 1.0 : -1.0;
    firstKnown += _first[i];
    firstTeam += _first[i] * us;
    total += _won[i] * us;
    if (us > 0) {
      wonUs += _won[i];
    } else {
      wonThem += _won[i];
    }
  }
  to[at] = wonUs;
  to[at + 1] = wonThem;
  to[at + 2] = s[_trick + 10] * 50 / 100;
  to[at + 3] = s[_trick + 11] + s[_trick + 13];
  for (var i = 0; i < 4; i++) {
    to[at + 4 + i] = _inHand[i];
  }
  to[at + 8] = _flag(firstTeam > 0);
  to[at + 9] = _flag(firstTeam < 0);
  to[at + 10] = (_out[0] + _out[1] + _out[2] + _out[3]) / 4;
  for (var i = 0; i < 4; i++) {
    final us = i.isEven ? 1.0 : -1.0;
    final applies = firstKnown * (1 - _out[i]);
    to[at + 11 + i] =
        (total - _won[i] * us + _won[i] * firstTeam - _inHand[i] * us) *
        applies;
    to[at + 15 + i] = applies;
  }
}

/// `value_inputs.endgame_context`: who is still in and how the trick closes,
/// into [to] from [at].
void _writeEndgameContext(Float64List s, Float64List to, int at) {
  _readOut(s);
  for (var i = 0; i < 4; i++) {
    _active[i] = 1 - _out[i];
    to[at + i] = _active[i];
  }
  final activeCount = _active[0] + _active[1] + _active[2] + _active[3];
  to[at + 4] = activeCount / 4;
  var free = 1.0;
  for (var k = 0; k < 3; k++) {
    to[at + 5 + k] = _active[k + 1] * free;
    free *= 1 - _active[k + 1];
  }
  var winnerOut = 0.0;
  var winnerActive = 0.0;
  for (var i = 0; i < 4; i++) {
    winnerOut += s[_trick + 11 + i] * _out[i];
    winnerActive += s[_trick + 11 + i] * _active[i];
  }
  final passes = s[_trick + 15] * 3;
  final lead = s[_trick];
  final others = activeCount - winnerActive;
  to[at + 8] = winnerOut;
  final waiting = others - passes;
  to[at + 9] = (waiting > 0 ? waiting : 0.0) * (1 - lead) / 3;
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

  /// [apply] of the inputs that are 1 at [ones] (ascending) and 0 elsewhere.
  @pragma('vm:unsafe:no-bounds-checks')
  void applyOnes(Int32List ones, Float64List out) {
    final bias = this.bias;
    final outputs = bias.length;
    final n = ones.length;
    _checkOutput(out);
    for (var k = 0; k < n; k++) {
      RangeError.checkValidIndex(ones[k], this, 'ones', inputs);
    }
    if (_sum.isEmpty) {
      for (var o = 0; o < outputs; o++) {
        var v = bias[o];
        for (var k = 0; k < n; k++) {
          v += _columns[ones[k] * outputs + o];
        }
        out[o] = v;
      }
      return;
    }
    final lanes = _sum.length;
    final columns = _lanes;
    for (var j = 0; j < lanes; j++) {
      var v = Float32x4.zero();
      for (var k = 0; k < n; k++) {
        v += columns[ones[k] * lanes + j];
      }
      out[4 * j] = bias[4 * j] + v.x;
      out[4 * j + 1] = bias[4 * j + 1] + v.y;
      out[4 * j + 2] = bias[4 * j + 2] + v.z;
      out[4 * j + 3] = bias[4 * j + 3] + v.w;
    }
  }

  /// The loops below skip bounds checks.
  void _checkOutput(Float64List out) {
    if (out.length < bias.length) {
      throw RangeError.range(out.length, bias.length, null, 'out.length');
    }
  }

  @pragma('vm:unsafe:no-bounds-checks')
  void apply(Float64List x, Float64List out) {
    final bias = this.bias;
    final outputs = bias.length;
    _checkOutput(out);
    if (x.length < inputs) {
      throw RangeError.range(x.length, inputs, null, 'x.length');
    }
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
  /// Updates the tokens [x] in place; unless [allTokens], only token 0 (all
  /// the value head reads): the others then hold nothing of use.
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
