import 'dart:math';
import 'dart:typed_data';

import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/nn/nn_tichu_call_strategy.dart';
import 'package:tichu/agents/tichu_call_strategy.dart';
import 'package:tichu/game/game_snapshot.dart';

/// A call as a policy (PPO self-play, `rl/ppo/call_actor.py`): the logit
/// of P(call) is the heuristic's margin
/// ([DefaultTichuCallStrategy.tichuMargin] for Tichu,
/// [DefaultTichuCallStrategy.grandMargin] for Grand Tichu) times
/// [marginWeight] plus a learned correction [residual] of the call
/// features ([callFeatures]). Trained from a zero correction, the actor
/// starts as the heuristic and learns where the heuristic is wrong.
class TichuCallActor {
  /// The learned correction of the logit (input [callFeatureCount]).
  final Mlp residual;

  /// Logit per point of heuristic margin.
  final double marginWeight;

  TichuCallActor(this.residual, this.marginWeight) {
    if (residual.inputSize != callFeatureCount) {
      throw ArgumentError.value(
        residual.inputSize,
        'residual.inputSize',
        'A call actor reads the $callFeatureCount call features.',
      );
    }
  }

  /// The metadata key of [marginWeight] (`rl/ppo/call_actor.py`).
  static const marginWeightKey = 'builder.margin_weight';

  /// The actor written by `rl/ppo/call_actor.py` to [bytes].
  factory TichuCallActor.fromBytes(Uint8List bytes) {
    final weight = double.tryParse(
      Mlp.metadataOf(bytes)[marginWeightKey] ?? '',
    );
    if (weight == null) {
      throw ArgumentError.value(
        bytes.length,
        'bytes',
        'Not a call actor: no $marginWeightKey.',
      );
    }
    return TichuCallActor(Mlp.fromSafetensorsBytes(bytes).$1, weight);
  }

  /// The logit of calling Tichu for [playerId] in [snapshot], given the
  /// heuristic [margin] there.
  double logit(GameSnapshot snapshot, String playerId, double margin) =>
      marginWeight * margin +
      residual.predict(callFeatures(snapshot, playerId));
}

/// Calls from [TichuCallActor]s: Tichu from [tichuActor], Grand Tichu from
/// [grandActor], each from [heuristic] when null, and calls before the
/// schupf from [heuristic]. With [random] a call is drawn with probability
/// sigmoid(logit) (self-play), otherwise an actor calls when the logit is
/// positive. Never a call when the partner called Grand Tichu.
class PolicyTichuCallStrategy implements TichuCallStrategy {
  final TichuCallActor? tichuActor;
  final TichuCallActor? grandActor;
  final DefaultTichuCallStrategy heuristic;
  final Random? random;

  const PolicyTichuCallStrategy({
    this.tichuActor,
    this.grandActor,
    this.heuristic = const DefaultTichuCallStrategy(),
    this.random,
  });

  @override
  Future<bool> shouldCallGrandTichu(GameSnapshot snapshot, String playerId) {
    final actor = grandActor;
    if (actor == null) {
      return heuristic.shouldCallGrandTichu(snapshot, playerId);
    }
    return _call(
      actor,
      snapshot,
      playerId,
      heuristic.grandMargin(snapshot, playerId),
    );
  }

  @override
  Future<bool> shouldCallTichuBeforeSchupf(
    GameSnapshot snapshot,
    String playerId,
  ) => heuristic.shouldCallTichuBeforeSchupf(snapshot, playerId);

  @override
  Future<bool> shouldCallTichu(GameSnapshot snapshot, String playerId) {
    final actor = tichuActor;
    if (actor == null) {
      return heuristic.shouldCallTichu(snapshot, playerId);
    }
    return _call(
      actor,
      snapshot,
      playerId,
      heuristic.tichuMargin(snapshot, playerId),
    );
  }

  /// [tichuActor]'s logit for [playerId]; null without that actor.
  double? tichuLogit(GameSnapshot snapshot, String playerId) => tichuActor
      ?.logit(snapshot, playerId, heuristic.tichuMargin(snapshot, playerId));

  /// [grandActor]'s logit for [playerId]; null without that actor.
  double? grandLogit(GameSnapshot snapshot, String playerId) => grandActor
      ?.logit(snapshot, playerId, heuristic.grandMargin(snapshot, playerId));

  Future<bool> _call(
    TichuCallActor actor,
    GameSnapshot snapshot,
    String playerId,
    double margin,
  ) async {
    if (DefaultTichuCallStrategy.partnerCalledGrand(snapshot, playerId)) {
      return false;
    }
    final logit = actor.logit(snapshot, playerId, margin);
    final random = this.random;
    if (random == null) return logit > 0;
    return random.nextDouble() < 1 / (1 + exp(-logit));
  }
}
