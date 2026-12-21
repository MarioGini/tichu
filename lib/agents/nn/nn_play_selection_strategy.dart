import 'dart:typed_data';

import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/legal_play_guard.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/nn/policy_sampling.dart';
import 'package:tichu/agents/nn/style_bias.dart';
import 'package:tichu/agents/play_selection_strategy.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// Play selection strategy powered by a neural network Q-value estimator.
///
/// For each legal play (and pass when legal), encodes the (state, action) pair
/// into a fixed-size feature vector and runs it through the MLP to get a
/// Q-value estimate. Picks the action with the highest Q-value.
///
/// As a [FullTurnPolicy] it decides the whole turn (including passing), so
/// the action set it sees at inference matches the one the BC writer records
/// for training.
///
/// Falls back to [DefaultPlaySelectionStrategy] when the network is null.
class NnPlaySelectionStrategy
    implements PlaySelectionStrategy, FullTurnPolicy, PointValuePolicy {
  final String playerId;
  final Mlp network;
  final PlaySelectionStrategy fallback;

  /// Scores every legal action of a decision: the state prefix goes through
  /// the first layer once, each action only adds its own features. This is
  /// the hot path of headless self-play and of the bots in the app.
  late final PrefixScorer _scorer =
      scorerFactory?.call(network, _prefixLength) ??
      (simd
          ? network.simdPrefixScorer(_prefixLength)
          : network.prefixScorer(_prefixLength));

  /// Card-location model whose holder probabilities follow the state
  /// features in the net's input (`rollout_train.py --belief-net`), as in
  /// DouZero+ and tichuengine.com: the policy sees the belief. Required
  /// for a net with [beliefInputCount] extra inputs, null otherwise.
  final BeliefModel? belief;

  /// Holder probabilities per card slot x (left, partner, right).
  static const int beliefInputCount = CardKnowledge.slotCount * 3;

  int get _prefixLength =>
      stateFeatureCount + (belief == null ? 0 : beliefInputCount);

  /// The state part of the net's input: the state features, then (with
  /// [belief]) the holder probabilities, slot-major.
  List<double> _prefix(FeatureEncoder encoder, GameSnapshot snapshot) {
    final belief = this.belief;
    if (belief == null) return encoder.stateFeatures;
    return [
      ...encoder.stateFeatures,
      for (final p in belief.holderProbabilities(snapshot, playerId)) ...p,
    ];
  }

  /// Builds the scorer instead of [simd] (the web: the wasm kernel).
  final PrefixScorerFactory? scorerFactory;

  /// Use float32 SIMD inference (headless runs; see [Mlp.simdPrefixScorer]).
  final bool simd;

  /// Style experiment: pass bonus / control-card penalty (see [StyleBias]).
  final StyleBias style;

  /// Points per unit of the net's output (its `target_std`).
  final double outputScale;

  /// Draw the turn from a softmax over the point values instead of taking
  /// the argmax (PPO self-play, headless `--policy-temperature`); null in
  /// the app.
  final PolicySampling? sampling;

  /// The action features of a decision, back to back, and their scores.
  Float64List _actionBuffer = Float64List(32 * actionFeatureCount);
  Float64List _values = Float64List(32);

  NnPlaySelectionStrategy({
    required this.playerId,
    required this.network,
    this.fallback = const DefaultPlaySelectionStrategy(),
    this.simd = false,
    this.scorerFactory,
    this.style = StyleBias.none,
    this.outputScale = 100,
    this.belief,
    this.sampling,
  }) {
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
  TichuTurn selectPlay(
    GameSnapshot snapshot,
    List<TichuTurn> plays,
    DeckState deck,
    List<Card> hand,
  ) {
    if (plays.isEmpty) {
      throw ArgumentError.value(plays, 'plays', 'Must not be empty.');
    }

    var legalPlays = LegalPlayGuard.strictLegalTurnsFromCandidates(
      deck: deck,
      hand: hand,
      candidates: plays,
    );

    if (legalPlays.isEmpty) {
      final recovered = LegalPlayGuard.firstLegalTurnBruteForce(
        deck: deck,
        hand: hand,
      );
      if (recovered != null) {
        legalPlays = [recovered];
      }
    }

    if (legalPlays.isEmpty) {
      throw StateError('No legal plays available for NN policy selection.');
    }

    if (legalPlays.length == 1) {
      return legalPlays.first;
    }

    return _argmax(snapshot, legalPlays, canPass: false)!;
  }

  @override
  TichuTurn? selectTurnOrPass(
    GameSnapshot snapshot,
    List<TichuTurn> legalTurns,
    DeckState deck,
    List<Card> hand, {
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

  /// Q(s, a) of each of [plays] (same order), for ranking candidates.
  List<double> qValues(GameSnapshot snapshot, List<TichuTurn> plays) =>
      _scores(snapshot, plays, canPass: false).toList();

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
  /// until the next call.
  Float64List _scores(
    GameSnapshot snapshot,
    List<TichuTurn> plays, {
    required bool canPass,
  }) {
    final encoder = FeatureEncoder(snapshot: snapshot, playerId: playerId);
    final scorer = _scorer..setPrefix(_prefix(encoder, snapshot));
    final count = plays.length + (canPass ? 1 : 0);
    if (_values.length < count) {
      _values = Float64List(count * 2);
      _actionBuffer = Float64List(count * 2 * actionFeatureCount);
    }
    final buffer = _actionBuffer;
    for (var i = 0; i < plays.length; i++) {
      encoder.writeActionFeatures(plays[i], buffer, i * actionFeatureCount);
    }
    if (canPass) {
      encoder.writeActionFeatures(
        TichuTurn(TurnType.none, const <Card>[]),
        buffer,
        plays.length * actionFeatureCount,
        isPass: true,
      );
    }
    scorer.scoreAll(buffer, count, _values);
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
    final spendPenalty =
        style.spendPenalty != 0 &&
            (snapshot.hands[playerId]?.length ?? 0) >= style.spendMinHand
        ? style.spendPenalty / outputScale
        : 0.0;

    for (var i = 0; i < plays.length; i++) {
      final play = plays[i];
      var qValue = values[i];
      if (spendPenalty != 0) {
        qValue -= spendPenalty * StyleBias.controls(play);
      }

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

    if (canPass &&
        values[plays.length] + style.passBonus / outputScale > bestValue) {
      return null;
    }

    return bestPlay ?? plays.first;
  }
}
