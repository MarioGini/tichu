import 'dart:typed_data';

import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/nn/safetensors.dart';
import 'package:tichu/agents/nn/value_model.dart';
import 'package:tichu/agents/nn/value_transformer.dart';
import 'package:tichu/agents/table_relationships.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/scoring/score_state.dart';

/// Ends a truncated search playout (`EndgameSearch.leafAfter`): the
/// expected round points from a position whose hands are all known (a
/// world of the search, never the real game).
///
/// The search only needs these two numbers, so any net (or none) can stand
/// behind it: the MLP [ValueModel], the [ValueTransformer] or a future one.
abstract interface class LeafEvaluator {
  /// Expected round points, calls included, of [playerId]'s team and of the
  /// other team.
  (double, double) roundPoints(GameSnapshot snapshot, String playerId);

  /// [roundPoints] of every (snapshot, player) of [leaves], in order: one
  /// batch for a net that runs batches faster (a search's rollouts end in
  /// many leaves at once).
  List<(double, double)> roundPointsAll(List<(GameSnapshot, String)> leaves);
}

/// The MLP value net: it predicts both teams' round points directly.
class MlpLeafEvaluator implements LeafEvaluator {
  final ValueModel model;

  const MlpLeafEvaluator(this.model);

  @override
  (double, double) roundPoints(GameSnapshot snapshot, String playerId) {
    final estimate = model.estimate(snapshot, playerId);
    return (estimate.us, estimate.them);
  }

  @override
  List<(double, double)> roundPointsAll(List<(GameSnapshot, String)> leaves) =>
      [for (final (snapshot, id) in leaves) roundPoints(snapshot, id)];
}

/// The value transformer: it predicts how the round ends (who goes out
/// first and last, double victories) and the card-point difference, calls
/// left out. The calls are added here from who goes out first.
class TransformerLeafEvaluator implements LeafEvaluator {
  final ValueTransformer net;

  const TransformerLeafEvaluator(this.net);

  @override
  (double, double) roundPoints(GameSnapshot snapshot, String playerId) =>
      _points(net.estimate(snapshot, playerId), snapshot, playerId);

  @override
  List<(double, double)> roundPointsAll(List<(GameSnapshot, String)> leaves) {
    final outcomes = net.estimateAll(leaves);
    return [
      for (final (i, (snapshot, id)) in leaves.indexed)
        _points(outcomes[i], snapshot, id),
    ];
  }

  /// The round points of [outcome] with the calls in [snapshot].
  static (double, double) _points(
    RoundOutcome outcome,
    GameSnapshot snapshot,
    String playerId,
  ) {
    final table = TableRelationships(snapshot, playerId);
    final seats = [
      playerId,
      table.playerBySeat(table.leftSeat()).id,
      table.partnerId!,
      table.playerBySeat(table.rightSeat()).id,
    ];
    return roundPointsOf(
      outcome,
      calls: [
        for (final id in seats)
          snapshot.scoreState.tichuCalls[id] ?? TichuCall.none,
      ],
      firstOut: switch (snapshot.scoreState.finishOrder) {
        [final first, ...] => seats.indexOf(first),
        _ => null,
      },
    );
  }
}

/// The expected round points (us, them) of [outcome], with the [calls] of
/// the seats (self, left, partner, right) and the seat already out first
/// ([firstOut], null when nobody is out yet).
///
/// The card points of a round sum to 100, or 200 for a double victory, so
/// with the difference they give each team's share; a call wins or loses
/// its bonus with whether its seat goes out first.
(double, double) roundPointsOf(
  RoundOutcome outcome, {
  required List<TichuCall> calls,
  int? firstOut,
}) {
  final total = 100 + 100 * (outcome.doubleUs + outcome.doubleThem);
  final diff = outcome.diff;
  var us = (total + diff) / 2;
  var them = (total - diff) / 2;
  final first = outcome.firstOut;
  if (firstOut != null) {
    for (var k = 0; k < 4; k++) {
      first[k] = k == firstOut ? 1 : 0;
    }
  }
  for (var k = 0; k < 4; k++) {
    final bonus = switch (calls[k]) {
      TichuCall.none => 0,
      TichuCall.tichu => 100,
      TichuCall.grandTichu => 200,
    };
    final won = bonus * (2 * first[k] - 1);
    if (k.isEven) {
      us += won;
    } else {
      them += won;
    }
  }
  return (us, them);
}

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
