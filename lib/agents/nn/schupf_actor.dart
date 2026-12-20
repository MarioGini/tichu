import 'dart:math';
import 'dart:typed_data';

import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/nn/nn_schupf_strategy.dart';
import 'package:tichu/agents/rule_schupf_strategy.dart';
import 'package:tichu/agents/schupf_strategy.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// The passes a [SchupfActor] chooses from: the sensible ones
/// ([SchupfFeatures.candidates], extended) and the rule's own.
class SchupfOptions {
  /// The 14 cards before the pass.
  final List<Card> hand;

  /// Each pass as (left, partner, right) indices of [hand].
  final List<(int, int, int)> passes;

  /// The index in [passes] of the rule's pass.
  final int rule;

  /// [SchupfFeatures.context].
  final List<double> context;

  const SchupfOptions._(this.hand, this.passes, this.rule, this.context);

  /// The options of [playerId] in [snapshot], with [strategy]'s pass.
  static Future<SchupfOptions> of(
    GameSnapshot snapshot,
    String playerId,
    RuleSchupfStrategy strategy,
  ) async {
    final hand = List<Card>.of(snapshot.hands[playerId] ?? const <Card>[]);
    final action = await strategy.selectSchupfCards(snapshot, playerId);
    final passes = SchupfFeatures.candidates(hand, extended: true);
    final own = _indices(hand, action);
    var rule = passes.indexOf(own);
    if (rule < 0) {
      rule = passes.length;
      passes.add(own);
    }
    return SchupfOptions._(
      hand,
      passes,
      rule,
      SchupfFeatures.context(snapshot, playerId),
    );
  }

  static (int, int, int) _indices(List<Card> hand, SchupfAction action) {
    final slots = [for (final c in hand) cardSlot(c)];
    return (
      slots.indexOf(cardSlot(action.toLeft)),
      slots.indexOf(cardSlot(action.toPartner)),
      slots.indexOf(cardSlot(action.toRight)),
    );
  }

  /// The index in [passes] of [action], or -1.
  int indexOf(SchupfAction action) => passes.indexOf(_indices(hand, action));
}

/// The pass as a policy (PPO self-play, `rl/ppo/schupf_actor.py`): the
/// logit of a pass is the net's score of its [SchupfFeatures] times
/// [logitScale], plus [ruleWeight] for the pass of [RuleSchupfStrategy].
/// It starts as the rule and learns where another pass is better.
class SchupfActor {
  final Mlp network;
  final double logitScale;
  final double ruleWeight;
  late final ColumnScorer _scorer = MlpColumnScorer(network);

  SchupfActor(
    this.network, {
    required this.logitScale,
    required this.ruleWeight,
  }) {
    if (network.inputSize != SchupfFeatures.size) {
      throw ArgumentError.value(
        network.inputSize,
        'network.inputSize',
        'A schupf actor reads the ${SchupfFeatures.size} schupf features.',
      );
    }
  }

  /// The metadata keys of [logitScale] and [ruleWeight].
  static const logitScaleKey = 'builder.logit_scale';
  static const ruleWeightKey = 'builder.rule_weight';

  /// The actor written by `rl/ppo/schupf_actor.py` to [bytes].
  factory SchupfActor.fromBytes(Uint8List bytes) {
    final meta = Mlp.metadataOf(bytes);
    final scale = double.tryParse(meta[logitScaleKey] ?? '');
    final rule = double.tryParse(meta[ruleWeightKey] ?? '');
    if (scale == null || rule == null) {
      throw ArgumentError.value(
        bytes.length,
        'bytes',
        'Not a schupf actor: no $logitScaleKey or $ruleWeightKey.',
      );
    }
    return SchupfActor(
      Mlp.fromSafetensorsBytes(bytes).$1,
      logitScale: scale,
      ruleWeight: rule,
    );
  }

  /// The logit of every pass of [options].
  Float64List logits(SchupfOptions options) {
    final slots = [for (final c in options.hand) cardSlot(c)];
    final base = Float64List(SchupfFeatures.size);
    for (final s in slots) {
      base[SchupfFeatures.handOffset + s] = 1;
    }
    base.setAll(SchupfFeatures.contextOffset, options.context);
    final count = options.passes.length;
    final columns = Int32List(count * 3);
    for (final (i, (l, p, r)) in options.passes.indexed) {
      columns[i * 3] = SchupfFeatures.leftOffset + slots[l];
      columns[i * 3 + 1] = SchupfFeatures.partnerOffset + slots[p];
      columns[i * 3 + 2] = SchupfFeatures.rightOffset + slots[r];
    }
    final out = Float64List(count);
    _scorer.scoreColumns(
      network.firstLayerPreActivation(base),
      columns,
      3,
      count,
      out,
    );
    for (var i = 0; i < count; i++) {
      out[i] *= logitScale;
    }
    out[options.rule] += ruleWeight;
    return out;
  }
}

/// Passes by [actor]: the pass with the highest logit, or with [random] one
/// drawn from their softmax (self-play).
class PolicySchupfStrategy implements SchupfStrategy {
  final SchupfActor actor;
  final RuleSchupfStrategy rule;
  final Random? random;

  const PolicySchupfStrategy({
    required this.actor,
    this.rule = const RuleSchupfStrategy(),
    this.random,
  });

  @override
  Future<SchupfAction> selectSchupfCards(
    GameSnapshot snapshot,
    String playerId,
  ) async {
    final options = await SchupfOptions.of(snapshot, playerId, rule);
    final (l, p, r) = options.passes[_choose(actor.logits(options))];
    return SchupfAction(
      playerId: playerId,
      toLeft: options.hand[l],
      toPartner: options.hand[p],
      toRight: options.hand[r],
    );
  }

  int _choose(Float64List logits) {
    var best = 0;
    for (var i = 1; i < logits.length; i++) {
      if (logits[i] > logits[best]) best = i;
    }
    final random = this.random;
    if (random == null) return best;
    final weights = [for (final z in logits) exp(z - logits[best])];
    var left = random.nextDouble() * weights.reduce((a, b) => a + b);
    for (var i = 0; i < weights.length; i++) {
      left -= weights[i];
      if (left < 0) return i;
    }
    return best;
  }
}
