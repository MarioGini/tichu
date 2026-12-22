import 'dart:typed_data';

import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/linear.dart';
import 'package:tichu/agents/nn/move_encoder.dart';
import 'package:tichu/agents/nn/safetensors.dart';
import 'package:tichu/agents/nn/value_transformer.dart';

/// The belief net that also reads the round's moves in order
/// (`rl/value/belief_transformer.py`): a state token, 14 card tokens (one
/// per rank, one for the specials) and a token per move.
class BeliefTransformer {
  static const String kind = 'belief_transformer';

  static const int _ranks = 13;
  static const int _suits = 4;
  static const int _holders = 3;
  static const int _stateTokens = 1 + _ranks + 1;

  /// First row of the move table for a card slot; the rows for how many
  /// moves ago a move was follow the cards'.
  static final int _cardRows = moveFieldSizes.reduce((a, b) => a + b);
  static final int _agoRows = _cardRows + CardKnowledge.slotCount;

  final int dim;

  /// Outputs after the marginals (`BeliefStructure`).
  final int structureCount;

  final SparseLinear _state;
  final Float64List _moves;
  final TokenEncoder _encoder;
  final LayerNorm _norm;
  final Linear _holderHead;
  final Linear _structureHead;

  BeliefTransformer._(
    this.dim,
    this.structureCount,
    this._state,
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
    return BeliefTransformer._(
      dim,
      structure,
      SparseLinear(
        file.tensor('state.weight', [_stateTokens * dim, stateFeatureCount]),
        file.tensor('state.bias', [_stateTokens * dim]),
        stateFeatureCount,
        simd: simd,
      ),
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
  Float64List outputs(List<double> s, MoveSequence log) {
    final fixed = Float64List(_stateTokens * dim);
    _state.apply(s, fixed);
    final x = [
      for (var t = 0; t < _stateTokens; t++)
        Float64List.sublistView(fixed, t * dim, (t + 1) * dim),
      ..._moveTokens(log),
    ];
    _encoder.encode(x, allTokens: true);
    final out = Float64List(
      CardKnowledge.slotCount * _holders + structureCount,
    );
    final logits = Float64List(_suits * _holders);
    for (var r = 0; r <= _ranks; r++) {
      _holderHead.apply(_norm.applied(x[1 + r], dim), logits);
      for (var card = 0; card < _suits; card++) {
        final slot = r < _ranks ? card * _ranks + r : _suits * _ranks + card;
        for (var k = 0; k < _holders; k++) {
          out[slot * _holders + k] = logits[card * _holders + k];
        }
      }
    }
    _structureHead.apply(
      _norm.applied(x[0], dim),
      Float64List.sublistView(out, CardKnowledge.slotCount * _holders),
    );
    return out;
  }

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
