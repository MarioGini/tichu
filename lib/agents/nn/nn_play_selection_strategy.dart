import 'dart:typed_data';

import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/nn/play_trunk.dart';
import 'package:tichu/agents/nn/policy_sampling.dart';
import 'package:tichu/agents/play_policy.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// Play selection strategy powered by a neural network Q-value estimator.
///
/// For each legal play (and pass when legal), encodes the (state, action) pair
/// into a fixed-size feature vector and runs it through the MLP to get a
/// Q-value estimate. Picks the action with the highest Q-value.
///
/// It decides the whole turn (including passing), so the action set it
/// sees at inference matches the one the BC writer records for training.
class NnPlaySelectionStrategy implements PlayPolicy {
  final int seat;
  final Mlp network;

  /// Scores every legal action of a decision: the state prefix goes through
  /// the first layer once, each action only adds its own features. This is
  /// the hot path of headless self-play and of the bots in the app.
  late final PrefixScorer _scorer = _scorerOf(network, _prefixLength);

  PrefixScorer _scorerOf(Mlp net, int prefixLength) =>
      scorerFactory?.call(net, prefixLength) ??
      (simd
          ? net.simdPrefixScorer(prefixLength)
          : net.prefixScorer(prefixLength));

  /// Card-location model whose holder probabilities follow the state
  /// features in the net's input (`rollout_train.py --belief-net`), as in
  /// DouZero+ and tichuengine.com: the policy sees the belief. Required
  /// for a net with [beliefInputCount] extra inputs, null otherwise.
  final BeliefModel? belief;

  /// Holder probabilities per card slot x (left, partner, right).
  static const int beliefInputCount = CardKnowledge.slotCount * 3;

  /// Runs the state part of a deep play net: [network] then reads its
  /// outputs in place of the state features. Null for a plain MLP.
  final TrunkRunner? trunk;

  /// A plain play net whose scores are added to those of [network]
  /// (`LoadedNet.base`).
  final Mlp? base;
  late final PrefixScorer? _baseScorer = switch (base) {
    final base? => _scorerOf(base, stateFeatureCount),
    null => null,
  };

  int get _prefixLength => network.inputSize - actionFeatureCount;

  /// The state part of the net's input: the state features, then (with
  /// [belief]) the holder probabilities, slot-major; or the [trunk]'s outputs.
  List<double> _prefix(FeatureEncoder encoder, GameSnapshot snapshot) {
    final trunk = this.trunk;
    if (trunk != null) {
      final inputs = _trunkInputs
        ..setAll(0, encoder.stateFeatures)
        ..fillRange(stateFeatureCount, trunkInputCount, 0);
      for (final i in roundInputs(snapshot, seat)) {
        inputs[stateFeatureCount + i] = 1;
      }
      return trunk.run(inputs);
    }
    final belief = this.belief;
    if (belief == null) return encoder.stateFeatures;
    return [
      ...encoder.stateFeatures,
      for (final p in belief.holderProbabilities(snapshot, seat)) ...p,
    ];
  }

  /// Builds the scorer instead of [simd] (the web: the wasm kernel).
  final PrefixScorerFactory? scorerFactory;

  /// Use float32 SIMD inference (headless runs; see [Mlp.simdPrefixScorer]).
  final bool simd;

  /// Points per unit of the net's output (its `target_std`).
  final double outputScale;

  /// Draw the turn from a softmax over the point values instead of taking
  /// the argmax (PPO self-play, headless `--policy-temperature`); null in
  /// the app.
  final PolicySampling? sampling;

  /// One set of buffers per isolate for all players' strategies: [_scores]
  /// uses them within one synchronous call, and searches build new bots for
  /// every decision.
  static final Float64List _stateBuffer = Float64List(stateFeatureCount);
  static final Float64List _trunkInputs = Float64List(trunkInputCount);

  /// The action features of a decision, back to back, and their scores.
  static Float64List _actionBuffer = Float64List(32 * actionFeatureCount);
  static Float64List _values = Float64List(32);
  static Float64List _baseValues = Float64List(32);

  NnPlaySelectionStrategy({
    required this.seat,
    required this.network,
    this.simd = false,
    this.scorerFactory,
    this.outputScale = 100,
    this.belief,
    this.trunk,
    this.base,
    this.sampling,
  }) {
    if (trunk != null) return;
    final expected =
        totalFeatureCount + (belief == null ? 0 : beliefInputCount);
    if (network.inputSize != expected) {
      throw ArgumentError.value(
        network.inputSize,
        'network.inputSize',
        'Policy was trained for a different feature schema; expected '
            '$expected inputs (rl/schema/feature_spec.json'
            '${belief == null ? '' : ' + belief'}). Retrain the policy, '
            'or export it with the belief net it was trained with.',
      );
    }
  }

  @override
  TichuTurn? selectTurnOrPass(
    GameSnapshot snapshot,
    List<TichuTurn> legalTurns, {
    required bool canPass,
  }) {
    if (legalTurns.isEmpty) {
      if (canPass) return null;
      throw StateError('No legal plays and pass is illegal.');
    }
    if (legalTurns.length == 1 && !canPass) return legalTurns.first;
    final sampling = this.sampling;
    if (sampling != null) {
      final i = sampling.draw(
        pointValues(snapshot, legalTurns, canPass: canPass),
      );
      return i < legalTurns.length ? legalTurns[i] : null;
    }
    return _argmax(snapshot, legalTurns, canPass: canPass);
  }

  /// Q of each of [plays] in round points and, with [canPass], of the
  /// pass (last): the prior of a search (`sequentialHalving`).
  @override
  List<double> pointValues(
    GameSnapshot snapshot,
    List<TichuTurn> plays, {
    required bool canPass,
  }) => [
    for (final q in _scores(snapshot, plays, canPass: canPass)) q * outputScale,
  ];

  /// Net output of each of [plays] and, with [canPass], of the pass
  /// (last), scored in one [PrefixScorer.scoreAll]. The view is valid
  /// until the next call (of any strategy).
  Float64List _scores(
    GameSnapshot snapshot,
    List<TichuTurn> plays, {
    required bool canPass,
  }) {
    final encoder = FeatureEncoder(
      snapshot: snapshot,
      seat: seat,
      stateBuffer: _stateBuffer,
    );
    final scorer = _scorer..setPrefix(_prefix(encoder, snapshot));
    final count = plays.length + (canPass ? 1 : 0);
    if (_values.length < count) {
      _values = Float64List(count * 2);
      _baseValues = Float64List(count * 2);
      _actionBuffer = Float64List(count * 2 * actionFeatureCount);
    }
    final buffer = _actionBuffer;
    for (var i = 0; i < plays.length; i++) {
      encoder.writeActionFeatures(plays[i], buffer, i * actionFeatureCount);
    }
    if (canPass) {
      encoder.writeActionFeatures(
        _pass,
        buffer,
        plays.length * actionFeatureCount,
        isPass: true,
      );
    }
    scorer.scoreAll(buffer, count, _values);
    final baseScorer = _baseScorer;
    if (baseScorer != null) {
      baseScorer
        ..setPrefix(encoder.stateFeatures)
        ..scoreAll(buffer, count, _baseValues);
      for (var i = 0; i < count; i++) {
        _values[i] += _baseValues[i];
      }
    }
    return Float64List.sublistView(_values, 0, count);
  }

  /// Highest-Q play among [plays], or `null` when [canPass] and the pass
  /// action scores strictly highest.
  TichuTurn? _argmax(
    GameSnapshot snapshot,
    List<TichuTurn> plays, {
    required bool canPass,
  }) {
    final values = _scores(snapshot, plays, canPass: canPass);

    TichuTurn? bestPlay;
    var bestValue = double.negativeInfinity;
    for (var i = 0; i < plays.length; i++) {
      final play = plays[i];
      final qValue = values[i];

      if (qValue > bestValue) {
        bestValue = qValue;
        bestPlay = play;
      } else if (qValue == bestValue && bestPlay != null) {
        // Tie-break by lower value (prefer cheaper plays).
        if (play.value < bestPlay.value) {
          bestPlay = play;
        }
      }
    }

    if (canPass && values[plays.length] > bestValue) {
      return null;
    }

    return bestPlay ?? plays.first;
  }
}

final TichuTurn _pass = TichuTurn.invalid;
