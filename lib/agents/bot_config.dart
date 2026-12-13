import 'dart:typed_data';

import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/heuristic_options.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/nn/nn_play_selection_strategy.dart';
import 'package:tichu/agents/nn/nn_schupf_strategy.dart';
import 'package:tichu/agents/nn/nn_tichu_call_strategy.dart';
import 'package:tichu/agents/nn/style_bias.dart';
import 'package:tichu/agents/partner_convention.dart';
import 'package:tichu/agents/play_selection_strategy.dart';
import 'package:tichu/agents/rule_schupf_reading.dart';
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

  const LoadedNet(this.network, this.targetMean, this.targetStd);

  factory LoadedNet.fromBytes(Uint8List bytes) {
    final (net, mean, std) = Mlp.fromSafetensorsBytes(bytes);
    return LoadedNet(net, mean, std);
  }
}

/// Which learned components a bot uses. Every component is optional; a
/// missing one falls back to the heuristic.
///
/// This is the single way bots are built — by the app (`LocalMatchRuntime`
/// agent factory) and by the headless training runner — so a policy that is
/// trained and evaluated headlessly behaves the same in the app.
class BotConfig {
  /// Play/pass policy (Q(s, a), `rl/rollout_loop.py`).
  final LoadedNet? play;

  /// Tichu call-value net (`rl/call_train.py`).
  final LoadedNet? tichu;

  /// Grand Tichu call-value net (`rl/call_train.py`).
  final LoadedNet? grandTichu;

  /// Call-value net for Tichu before the schupf (`rl/call_train.py`).
  final LoadedNet? preSchupfTichu;

  /// Schupf value net (`rl/schupf_train.py`).
  final LoadedNet? schupf;

  /// The schupf net scores the extended candidate set (see
  /// [SchupfFeatures.candidates]).
  final bool schupfExtended;

  /// Heuristic call thresholds (used when no call net is given).
  final DefaultTichuCallStrategy calls;

  /// Card-location net (`rl/belief_train.py`) for a play net trained with
  /// belief inputs (`rollout_train.py --belief-net`); ignored by a play net
  /// without them.
  final LoadedNet? belief;

  /// Partner-passing convention of the learned schupf (needs [schupf]);
  /// the team's search reads its partner's promise via
  /// [EndgameSearch.partnerConvention].
  final PartnerConvention partnerConvention;

  /// Pass with the hand-written [RuleSchupfStrategy] (tichuengine.com's
  /// 2+HC Odd and Odd Left conventions) instead of [schupf] or the
  /// heuristic; the team's search reads the partner's promise.
  final bool ruleSchupf;

  /// With [ruleSchupf]: whose passes the search reads as the rule's (the
  /// partner's 2+HC Odd promise and choice; with
  /// [RuleSchupfReading.table] the opponents' too, right when every bot at
  /// the table passes by it, as in the app; humans are never read).
  /// [RuleSchupfReading.none] passes by the rule but reads nothing (an
  /// experiment: what the pass alone is worth).
  final RuleSchupfReading ruleSchupfReading;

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

  const BotConfig({
    this.play,
    this.tichu,
    this.grandTichu,
    this.preSchupfTichu,
    this.schupf,
    this.schupfExtended = false,
    this.partnerConvention = PartnerConvention.none,
    this.ruleSchupf = false,
    this.ruleSchupfReading = RuleSchupfReading.partner,
    this.belief,
    this.calls = const DefaultTichuCallStrategy(),
    this.callMargin = 0,
    this.simdInference = false,
    this.style = StyleBias.none,
    this.heuristicOptions = HeuristicOptions.latest,
    this.endgameSearch,
    this.playScorer,
    this.schupfScorer,
    this.playStrategy,
  });

  /// This config with [search] as its endgame search (null = off).
  BotConfig withEndgameSearch(EndgameSearch? search) =>
      _with(search, playStrategy);

  /// This config with [strategy] choosing the plays instead of [play].
  BotConfig withPlayStrategy(
    PlaySelectionStrategy Function(String playerId) strategy,
  ) => _with(endgameSearch, strategy);

  BotConfig _with(
    EndgameSearch? search,
    PlaySelectionStrategy Function(String playerId)? strategy,
  ) => BotConfig(
    play: play,
    tichu: tichu,
    grandTichu: grandTichu,
    preSchupfTichu: preSchupfTichu,
    schupf: schupf,
    schupfExtended: schupfExtended,
    partnerConvention: partnerConvention,
    ruleSchupf: ruleSchupf,
    ruleSchupfReading: ruleSchupfReading,
    belief: belief,
    calls: calls,
    callMargin: callMargin,
    simdInference: simdInference,
    style: style,
    heuristicOptions: heuristicOptions,
    endgameSearch: search,
    playScorer: playScorer,
    schupfScorer: schupfScorer,
    playStrategy: strategy,
  );

  /// The belief model the play net reads, if it was trained with one.
  BeliefModel? _playBelief(LoadedNet play) {
    if (play.network.inputSize == totalFeatureCount) return null;
    final belief = this.belief;
    if (belief == null) {
      throw ArgumentError(
        'The play net takes belief inputs; pass the belief net it was '
        'trained with.',
      );
    }
    return BeliefModel(belief.network);
  }

  /// The convention this bot's search reads from its partner's pass.
  PartnerConvention get convention => !ruleSchupf
      ? partnerConvention
      : ruleSchupfReading == RuleSchupfReading.none
      ? PartnerConvention.none
      : RuleSchupfStrategy.convention;

  /// The pure heuristic bot.
  static const heuristic = BotConfig();

  /// Build the agent for [playerId].
  PlayerAgent build(String playerId) {
    final play = this.play;
    final schupf = this.schupf;
    final playStrategy = this.playStrategy;
    final convention = this.convention;
    final search = convention == PartnerConvention.none
        ? endgameSearch
        : endgameSearch?.copyWith(
            partnerConvention: convention,
            ruleSchupfReading: ruleSchupf
                ? ruleSchupfReading
                : RuleSchupfReading.none,
          );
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
                  )),
      tichuCallStrategy:
          tichu == null && grandTichu == null && preSchupfTichu == null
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
      schupfStrategy: ruleSchupf
          ? RuleSchupfStrategy(calls: calls)
          : schupf == null
          ? DefaultSchupfStrategy(calls: calls)
          : NnSchupfStrategy(
              network: schupf.network,
              extended: schupfExtended,
              convention: partnerConvention,
              scorer: schupfScorer?.call(schupf.network),
            ),
    );
  }
}
