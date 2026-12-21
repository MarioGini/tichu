import 'dart:math';
import 'dart:typed_data';

import 'package:tichu/agents/bot_schupf.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/heuristic_options.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/nn/nn_play_selection_strategy.dart';
import 'package:tichu/agents/nn/nn_schupf_strategy.dart';
import 'package:tichu/agents/nn/nn_tichu_call_strategy.dart';
import 'package:tichu/agents/nn/policy_sampling.dart';
import 'package:tichu/agents/nn/schupf_net.dart';
import 'package:tichu/agents/nn/style_bias.dart';
import 'package:tichu/agents/nn/tichu_call_actor.dart';
import 'package:tichu/agents/partner_convention.dart';
import 'package:tichu/agents/play_selection_strategy.dart';
import 'package:tichu/agents/rule_schupf_strategy.dart';
import 'package:tichu/agents/schupf_strategy.dart';
import 'package:tichu/agents/smart_ai_agent.dart';
import 'package:tichu/agents/tichu_call_strategy.dart';
import 'package:tichu/game/player_agent.dart';

/// A loaded network plus the denormalisation from its safetensors metadata.
///
/// Platform-neutral (no `dart:io`): the app loads bytes from assets, the
/// headless runner from files.
class LoadedNet {
  final Mlp network;
  final double targetMean;
  final double targetStd;

  /// The belief net a play net with belief inputs carries
  /// (`rollout_train.py --belief-net`, [Mlp.beliefPrefix]): its holder
  /// probabilities follow the state features. Null for other nets.
  final Mlp? belief;

  const LoadedNet(this.network, this.targetMean, this.targetStd, {this.belief});

  factory LoadedNet.fromBytes(Uint8List bytes) {
    final (net, mean, std) = Mlp.fromSafetensorsBytes(bytes);
    return LoadedNet(
      net,
      mean,
      std,
      belief: Mlp.carries(bytes, Mlp.beliefPrefix)
          ? Mlp.fromSafetensorsBytes(bytes, prefix: Mlp.beliefPrefix).$1
          : null,
    );
  }
}

/// Which learned components a bot uses. Every component is optional; a
/// missing one falls back to the heuristic.
///
/// This is the single way bots are built — by the app (`LocalMatchRuntime`
/// agent factory) and by the headless training runner — so a policy that is
/// trained and evaluated headlessly behaves the same in the app.
class BotConfig {
  /// Play/pass policy (Q(s, a), `rl/play/rollout_loop.py`).
  final LoadedNet? play;

  /// Tichu call-value net (`rl/schupf_calls/call_train.py`).
  final LoadedNet? tichu;

  /// Grand Tichu call-value net (`rl/schupf_calls/call_train.py`).
  final LoadedNet? grandTichu;

  /// Call-value net for Tichu before the schupf (`rl/schupf_calls/call_train.py`).
  final LoadedNet? preSchupfTichu;

  /// Schupf value net (`rl/schupf_calls/schupf_train.py`).
  final LoadedNet? schupf;

  /// Pass with the schupf net, free to pass any card, instead of
  /// [ruleSchupf], [schupf] or the heuristic. It promises the partner
  /// nothing: the search reads no convention.
  final SchupfNet? schupfNet;

  /// [schupf] scores the extended candidate set (see
  /// [SchupfFeatures.candidates]).
  final bool schupfExtended;

  /// Heuristic call thresholds (used when no call net is given).
  final DefaultTichuCallStrategy calls;

  /// Partner-passing convention of the learned schupf (needs [schupf]);
  /// the team's search reads its partner's promise via
  /// [EndgameSearch.partnerConvention].
  /// Ignored with [ruleSchupf], which keeps its own convention. A
  /// convention other than none replaces [endgameSearch]'s own.
  final PartnerConvention partnerConvention;

  /// Pass with the hand-written [RuleSchupfStrategy] (tichuengine.com's
  /// 2+HC Odd to the partner, Fuegi's order to the opponents) instead of
  /// [schupf] or the heuristic; the team's search reads the partner's
  /// promise.
  final bool ruleSchupf;

  /// The heuristic schupf (no [ruleSchupf], no [schupf]) passes the
  /// partner the strongest card ([DefaultSchupfStrategy.bestToPartner]).
  final bool bestToPartner;

  /// Heuristic rules used for everything not covered by a learned net.
  final HeuristicOptions heuristicOptions;

  /// Required call advantage (round points) before calling (Grand) Tichu.
  final double callMargin;

  /// Float32 SIMD inference for the play net: ~3x faster simulation when
  /// compiled ahead of time (headless runner, the app outside the web).
  final bool simdInference;

  /// Style experiment for the play net (headless `--style=`); none in the app.
  final StyleBias style;

  /// Decision-time endgame search (needs a play net and a driver that runs
  /// [EndgameSearcher]); null = off.
  final EndgameSearch? endgameSearch;

  /// Scorer for the play net instead of the Dart ones (the web: the wasm
  /// SIMD kernel, `WasmMlpKernel`); null = [simdInference] decides.
  final PrefixScorerFactory? playScorer;

  /// Scorer for the schupf net's candidate passes instead of the Dart one
  /// (the headless runner: the native kernel); null = Dart.
  final ColumnScorerFactory? schupfScorer;

  /// A play strategy per player instead of [play]'s (e.g. the transformer
  /// play net, `TransformerPlayStrategy`); with it, [play] is not used.
  final PlaySelectionStrategy Function(String playerId)? playStrategy;

  /// The play net draws its turns from a softmax instead of taking the
  /// argmax (PPO self-play); null in the app.
  final PolicySampling? playSampling;

  /// Tichu calls from a learned call policy (`rl/ppo/call_actor.py`)
  /// instead of [tichu] or the heuristic.
  final TichuCallActor? tichuActor;

  /// Grand Tichu calls from a learned call policy instead of [grandTichu]
  /// or the heuristic.
  final TichuCallActor? grandActor;

  /// [tichuActor] and [grandActor] draw their calls with this (PPO
  /// self-play); null = they call when the logit is positive.
  final Random? callSampling;

  const BotConfig({
    this.play,
    this.tichu,
    this.grandTichu,
    this.preSchupfTichu,
    this.schupf,
    this.schupfNet,
    this.schupfExtended = false,
    this.partnerConvention = PartnerConvention.none,
    this.ruleSchupf = false,
    this.bestToPartner = false,
    this.calls = const DefaultTichuCallStrategy(),
    this.callMargin = 0,
    this.simdInference = false,
    this.style = StyleBias.none,
    this.heuristicOptions = HeuristicOptions.latest,
    this.endgameSearch,
    this.playScorer,
    this.schupfScorer,
    this.playStrategy,
    this.playSampling,
    this.tichuActor,
    this.grandActor,
    this.callSampling,
  });

  /// This config with [search] as its endgame search (null = off).
  BotConfig withEndgameSearch(EndgameSearch? search) =>
      _with(search, playStrategy);

  /// This config with [strategy] choosing the plays instead of [play].
  BotConfig withPlayStrategy(
    PlaySelectionStrategy Function(String playerId) strategy,
  ) => _with(endgameSearch, strategy);

  /// This config calling Tichu by [tichu] and Grand Tichu by [grand] (null:
  /// as before); with [sampling] the actors draw their calls
  /// ([callSampling]; null: as before).
  BotConfig withCallActors({
    TichuCallActor? tichu,
    TichuCallActor? grand,
    Random? sampling,
  }) => _with(
    endgameSearch,
    playStrategy,
    tichuActor: tichu,
    grandActor: grand,
    callSampling: sampling,
  );

  /// This config passing with [net].
  BotConfig withSchupfNet(SchupfNet net) =>
      _with(endgameSearch, playStrategy, schupfNet: net);

  /// This config passing at the schupf as [schupf] says (the app's
  /// option): [BotSchupf.twoHighCardsOdd] by [RuleSchupfStrategy],
  /// [BotSchupf.bestToPartner] by the heuristic with [bestToPartner]
  /// (neither with a net).
  /// [BotSchupf.learned] by its own [schupfNet].
  BotConfig withSchupf(BotSchupf schupf) => switch (schupf) {
    BotSchupf.learned => this,
    BotSchupf.twoHighCardsOdd => _with(
      endgameSearch,
      playStrategy,
      ruleSchupf: true,
      bestToPartner: false,
      noSchupfNet: true,
    ),
    BotSchupf.bestToPartner => _with(
      endgameSearch,
      playStrategy,
      ruleSchupf: false,
      bestToPartner: true,
      noSchupfNet: true,
    ),
  };

  BotConfig _with(
    EndgameSearch? search,
    PlaySelectionStrategy Function(String playerId)? strategy, {
    bool? ruleSchupf,
    bool? bestToPartner,
    bool noSchupfNet = false,
    SchupfNet? schupfNet,
    TichuCallActor? tichuActor,
    TichuCallActor? grandActor,
    Random? callSampling,
  }) => BotConfig(
    play: play,
    tichu: tichu,
    grandTichu: grandTichu,
    preSchupfTichu: preSchupfTichu,
    schupf: noSchupfNet ? null : schupf,
    schupfNet: noSchupfNet ? null : schupfNet ?? this.schupfNet,
    schupfExtended: schupfExtended,
    partnerConvention: noSchupfNet ? PartnerConvention.none : partnerConvention,
    ruleSchupf: ruleSchupf ?? this.ruleSchupf,
    bestToPartner: bestToPartner ?? this.bestToPartner,
    calls: calls,
    callMargin: callMargin,
    simdInference: simdInference,
    style: style,
    heuristicOptions: heuristicOptions,
    endgameSearch: search,
    playScorer: playScorer,
    schupfScorer: schupfScorer,
    playStrategy: strategy,
    playSampling: playSampling,
    tichuActor: tichuActor ?? this.tichuActor,
    grandActor: grandActor ?? this.grandActor,
    callSampling: callSampling ?? this.callSampling,
  );

  /// The belief model the play net reads: the one it carries.
  static BeliefModel? _playBelief(LoadedNet play) => switch (play.belief) {
    final Mlp belief => BeliefModel(belief),
    null => null,
  };

  /// The convention this bot's passes keep and its search reads.
  PartnerConvention get convention => schupfNet != null
      ? PartnerConvention.none
      : ruleSchupf
      ? RuleSchupfStrategy.convention
      : partnerConvention;

  /// The pure heuristic bot.
  static const heuristic = BotConfig();

  /// Build the agent for [playerId].
  PlayerAgent build(String playerId) {
    final play = this.play;
    final schupf = this.schupf;
    final schupfNet = this.schupfNet;
    final playStrategy = this.playStrategy;
    final convention = this.convention;
    final search = convention == PartnerConvention.none
        ? endgameSearch
        : endgameSearch?.copyWith(partnerConvention: convention);
    return SmartAiAgent(
      playerId,
      options: heuristicOptions,
      // The search needs the play net's moves to improve on.
      endgameSearch: play == null && playStrategy == null ? null : search,
      playSelectionStrategy: playStrategy != null
          ? playStrategy(playerId)
          : (play == null
                ? null
                : NnPlaySelectionStrategy(
                    playerId: playerId,
                    network: play.network,
                    simd: simdInference,
                    scorerFactory: playScorer,
                    style: style,
                    outputScale: play.targetStd,
                    belief: _playBelief(play),
                    sampling: playSampling,
                  )),
      tichuCallStrategy: tichuActor != null || grandActor != null
          ? PolicyTichuCallStrategy(
              tichuActor: tichuActor,
              grandActor: grandActor,
              heuristic: calls,
              random: callSampling,
            )
          : tichu == null && grandTichu == null && preSchupfTichu == null
          ? calls
          : NnTichuCallStrategy(
              tichuNetwork: tichu?.network,
              grandTichuNetwork: grandTichu?.network,
              tichuScale: tichu?.targetStd ?? 100,
              grandTichuScale: grandTichu?.targetStd ?? 100,
              preSchupfTichuNetwork: preSchupfTichu?.network,
              preSchupfTichuScale: preSchupfTichu?.targetStd ?? 100,
              fallback: calls,
              margin: callMargin,
            ),
      schupfStrategy:
          schupfNet ??
          (ruleSchupf
              ? RuleSchupfStrategy(calls: calls)
              : schupf == null
              ? DefaultSchupfStrategy(
                  calls: calls,
                  bestToPartner: bestToPartner,
                )
              : NnSchupfStrategy(
                  network: schupf.network,
                  extended: schupfExtended,
                  convention: partnerConvention,
                  scorer: schupfScorer?.call(schupf.network),
                )),
    );
  }
}
