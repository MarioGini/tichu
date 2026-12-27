import 'dart:typed_data';

import 'package:tichu/agents/match_chance.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/nn/safetensors.dart';
import 'package:tichu/agents/nn/value_model.dart';
import 'package:tichu/agents/nn/value_transformer.dart';
import 'package:tichu/agents/table_relationships.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/scoring/score_state.dart';

/// Ends a truncated search playout (`EndgameSearch.leafAfter`): how good
/// a position is whose hands are all known (a world of the search, never
/// the real game).
///
/// The search only needs this number, so any net (or none) can stand
/// behind it: the MLP [ValueModel], the [ValueTransformer] or a future one.
abstract interface class LeafEvaluator {
  /// The expected [MatchChance.lead] of the round, calls included, for the
  /// player's team, for every (snapshot, player) of [leaves], in order: one
  /// batch for a net that runs batches faster (a search's rollouts end in
  /// many leaves at once).
  List<double> leads(List<(GameSnapshot, String)> leaves);
}

/// The MLP value net: it predicts both teams' round points directly.
class MlpLeafEvaluator implements LeafEvaluator {
  final ValueModel model;

  const MlpLeafEvaluator(this.model);

  @override
  List<double> leads(List<(GameSnapshot, String)> leaves) => [
    for (final (snapshot, id) in leaves)
      switch (model.estimate(snapshot, id)) {
        final e => _chance(snapshot, id).lead(e.us, e.them),
      },
  ];
}

/// The value transformer: it predicts how the round ends (who goes out
/// first and last, double victories) and the card-point difference, calls
/// left out. The calls are added here from who goes out first.
class TransformerLeafEvaluator implements LeafEvaluator {
  final ValueTransformer net;

  const TransformerLeafEvaluator(this.net);

  @override
  List<double> leads(List<(GameSnapshot, String)> leaves) {
    final leads = Float64List(leaves.length);
    net.readEstimates(leaves, (i, outcome) {
      final (snapshot, id) = leaves[i];
      leads[i] = _lead(outcome, snapshot, id);
    });
    return leads;
  }

  static double _lead(
    RoundOutcome outcome,
    GameSnapshot snapshot,
    String playerId,
  ) {
    final mySeat = TableRelationships(snapshot, playerId).mySeat;
    final score = snapshot.scoreState;
    final finishOrder = score.finishOrder;
    final bonus = _bonus..fillRange(0, 4, 0);
    int? firstOut;
    for (var i = 0; i < snapshot.players.length; i++) {
      final player = snapshot.players[i];
      final seat = (player.seat - mySeat + 4) % 4;
      bonus[seat] = switch (score.tichuCalls[player.id] ?? TichuCall.none) {
        TichuCall.none => 0,
        TichuCall.tichu => 100,
        TichuCall.grandTichu => 200,
      };
      if (finishOrder.isNotEmpty && finishOrder.first == player.id) {
        firstOut = seat;
      }
    }
    return _chance(
      snapshot,
      playerId,
    ).expectedLead(outcome, bonus: bonus, firstOut: firstOut);
  }

  /// Scratch of [_lead]: the call points of each relative seat.
  static final Int32List _bonus = Int32List(4);
}

MatchChance _chance(GameSnapshot snapshot, String playerId) => MatchChance.of(
  snapshot.scoreState,
  TableRelationships(snapshot, playerId).mySeat % 2,
);

/// The leaf evaluator in a safetensors file: a value transformer
/// (`rl/value/value_export.py`; its encoder layers on [encoder], default Dart) or
/// an MLP value net (`rl/value/value_train.py`).
LeafEvaluator loadLeafEvaluator(
  Uint8List bytes, {
  TokenEncoderFactory? encoder,
}) {
  if (Safetensors.parse(bytes).metadata['kind'] == 'value_transformer') {
    return TransformerLeafEvaluator(
      ValueTransformer.fromSafetensorsBytes(bytes, encoder: encoder),
    );
  }
  final (network, _, scale) = Mlp.fromSafetensorsBytes(bytes);
  return MlpLeafEvaluator(ValueModel(network, scale: scale));
}
