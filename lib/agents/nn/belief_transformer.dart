import 'dart:typed_data';

import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/linear.dart';
import 'package:tichu/agents/nn/move_encoder.dart';
import 'package:tichu/agents/nn/safetensors.dart';
import 'package:tichu/agents/nn/value_transformer.dart';

/// What the belief net makes of one decision: the normed state token and 14
/// card tokens (one per rank, one for the specials), and the logits read from
/// them ([BeliefTransformer.outputs]).
typedef BeliefTokens = ({List<Float64List> tokens, Float64List logits});

/// The belief net that also reads the round's moves in order
/// (`rl/value/belief_transformer.py`): a state token, 14 card tokens (one
/// per rank, one for the specials) and a token per move. The state and card
/// tokens read a narrow summary of the state features; a card token also
/// what is known about its own cards, by weights all ranks share.
class BeliefTransformer {
  static const String kind = 'belief_transformer';

  static const int _ranks = 13;
  static const int _suits = 4;
  static const int _holders = 3;
  static const int _stateTokens = 1 + _ranks + 1;

  static const int _summaryWidth = 64;

  /// The state features the summary reads, from .. to: all but the trick
  /// (the moves tell it), the shape of my hand, the claim analysis, the
  /// partner's signal and whose turn it is.
  static const List<(int, int)> _summaryInputs = [
    (handOffset, trickOffset),
    (seatsOffset, handStructureOffset),
    (historyOffset, turnOffset),
    (receivedOffset, partnerSignalOffset),
  ];

  /// State features given once per rank (13, then the 4 specials): unseen;
  /// per other player played, received.
  static final List<int> _byRank = [
    unseenOffset,
    for (final (start, width) in const [
      (historyOffset, historyFeatureCount ~/ 3),
      (receivedOffset, receivedRankFeatureCount ~/ 3),
    ])
      for (var k = 0; k < 3; k++) start + k * width,
  ];

  /// Per card of a token who holds it, if the decider passed it.
  static const int _known = _suits * _holders;

  static final int _rankFeatures = 2 * _suits + _byRank.length + _known;
  static final int _cardFeatures =
      _rankFeatures + _suits * (2 + _byRank.length) + _known;

  /// The state feature behind each input of a rank's card token but the last
  /// [_known].
  static List<int> _featuresOf(int rank) => [
    for (final start in const [handOffset, playedOffset])
      for (var suit = 0; suit < _suits; suit++) start + suit * _ranks + rank,
    for (final start in _byRank) start + rank,
  ];

  /// The same of the specials' token, whose inputs follow the ranks'.
  static final List<int> _specialFeatures = [
    for (final start in [
      handOffset + _suits * _ranks,
      playedOffset + _suits * _ranks,
      for (final start in _byRank) start + _ranks,
    ])
      for (var card = 0; card < _suits; card++) start + card,
  ];

  /// First row of the move table for a card slot; the rows for how many
  /// moves ago a move was follow the cards'.
  static final int _cardRows = moveFieldSizes.reduce((a, b) => a + b);
  static final int _agoRows = _cardRows + CardKnowledge.slotCount;

  final int dim;

  /// Outputs after the marginals (`BeliefStructure`).
  final int structureCount;

  final SparseLinear _summary;
  final Linear _state;
  final SparseLinear _cards;
  final Float64List _moves;
  final TokenEncoder _encoder;
  final LayerNorm _norm;
  final Linear _holderHead;
  final Linear _structureHead;

  BeliefTransformer._(
    this.dim,
    this.structureCount,
    this._summary,
    this._state,
    this._cards,
    this._moves,
    this._encoder,
    this._norm,
    this._holderHead,
    this._structureHead,
  );

  /// The net in [file]; [encoder] runs its encoder layers (null: the Dart
  /// layers), [simd] as in [ValueTransformer.fromSafetensorsBytes].
  factory BeliefTransformer.read(
    Safetensors file, {
    TokenEncoderFactory? encoder,
    bool simd = simdByDefault,
  }) {
    final dim = int.parse(file.meta('dim'));
    final heads = int.parse(file.meta('heads'));
    final layers = int.parse(file.meta('layers'));
    final structure = int.parse(file.meta('structure'));
    Linear head(String name, int outputs) => Linear(
      file.tensor('$name.weight', [outputs, dim]),
      file.tensor('$name.bias', [outputs]),
      dim,
      simd: simd,
    );
    SparseLinear sparse(String name, int inputs, int outputs) => SparseLinear(
      file.tensor('$name.weight', [outputs, inputs]),
      Float64List(outputs),
      inputs,
      simd: simd,
    );
    return BeliefTransformer._(
      dim,
      structure,
      sparse(
        'summary',
        _summaryInputs.fold(0, (n, range) => n + range.$2 - range.$1),
        _summaryWidth,
      ),
      Linear(
        file.tensor('state.weight', [_stateTokens * dim, _summaryWidth]),
        file.tensor('state.bias', [_stateTokens * dim]),
        _summaryWidth,
        simd: simd,
      ),
      sparse('cards', _cardFeatures, dim),
      file.tensor('moves.weight', [_agoRows + moveLimit, dim]),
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
      LayerNorm(
        file.tensor('norm.weight', [dim]),
        file.tensor('norm.bias', [dim]),
      ),
      head('holders', _suits * _holders),
      head('structure', structure),
    );
  }

  /// The logits for state features [s] and the moves [log]: card slot x
  /// holder, then the structure heads.
  Float64List outputs(Float64List s, MoveSequence log) => run(s, log).logits;

  /// [outputs] and the tokens they were read from.
  BeliefTokens run(Float64List s, MoveSequence log) {
    final summary = Float64List(_summaryWidth);
    final read = Float64List(_summary.inputs);
    var next = 0;
    for (final (from, to) in _summaryInputs) {
      for (var i = from; i < to; i++) {
        read[next++] = s[i];
      }
    }
    _summary.apply(read, summary);
    final fixed = Float64List(_stateTokens * dim);
    _state.apply(summary, fixed);
    final own = Float64List(_cardFeatures);
    final token = Float64List(dim);
    for (var r = 0; r <= _ranks; r++) {
      own.fillRange(0, _cardFeatures, 0);
      final first = r < _ranks ? 0 : _rankFeatures;
      final features = r < _ranks ? _featuresOf(r) : _specialFeatures;
      for (final (i, feature) in features.indexed) {
        own[first + i] = s[feature];
      }
      for (var card = 0; card < _suits; card++) {
        final at = log.playedAt[_slot(r, card)];
        for (var k = 0; k < _holders; k++) {
          if (at == MoveSequence.heldBy(k)) {
            own[first + features.length + card * _holders + k] = 1;
          }
        }
      }
      _cards.apply(own, token);
      for (var d = 0; d < dim; d++) {
        fixed[(1 + r) * dim + d] += token[d];
      }
    }
    final x = [
      for (var t = 0; t < _stateTokens; t++)
        Float64List.sublistView(fixed, t * dim, (t + 1) * dim),
      ..._moveTokens(log),
    ];
    _encoder.encode(x, allTokens: true);
    final tokens = [
      for (var t = 0; t < _stateTokens; t++) _norm.applied(x[t], dim),
    ];
    final out = Float64List(
      CardKnowledge.slotCount * _holders + structureCount,
    );
    final logits = Float64List(_suits * _holders);
    for (var r = 0; r <= _ranks; r++) {
      _holderHead.apply(tokens[1 + r], logits);
      for (var card = 0; card < _suits; card++) {
        final slot = _slot(r, card);
        for (var k = 0; k < _holders; k++) {
          out[slot * _holders + k] = logits[card * _holders + k];
        }
      }
    }
    _structureHead.apply(
      tokens[0],
      Float64List.sublistView(out, CardKnowledge.slotCount * _holders),
    );
    return (tokens: tokens, logits: out);
  }

  /// The slot of a card token's [card]-th card: a suit of a rank, a special.
  static int _slot(int token, int card) =>
      token < _ranks ? card * _ranks + token : _suits * _ranks + card;

  List<Float64List> _moveTokens(MoveSequence log) {
    final tokens = [for (final _ in log.moves) Float64List(dim)];
    void add(int move, int row) {
      final token = tokens[move];
      final from = row * dim;
      for (var d = 0; d < dim; d++) {
        token[d] += _moves[from + d];
      }
    }

    for (final (i, move) in log.moves.indexed) {
      var first = 0;
      for (var f = 0; f < moveFieldCount; f++) {
        add(i, first + move[f]);
        first += moveFieldSizes[f];
      }
      add(i, _agoRows + tokens.length - 1 - i);
    }
    for (final (slot, move) in log.playedAt.indexed) {
      if (move >= 0) add(move, _cardRows + slot);
    }
    return tokens;
  }
}
