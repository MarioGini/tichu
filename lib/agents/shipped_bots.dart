import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/tichu_call_strategy.dart';

/// The shipped bots: the assets and settings the app plays with
/// (`AppBots`): v11, [config] with [valueSearch] and the value net
/// [valueAsset]. [endgameSearch] is v10's search (headless `--ai=v10`).
/// Plain Dart, so the headless runner builds the same bot (`--ai=v11`).
abstract final class ShippedBots {
  /// The shipped bot (v11) around its play net [play] ([playPolicyAsset]):
  /// the one definition the app (`AppBots`) and the headless `--ai=v11`
  /// build, so a duel against `v11` is a duel against the app. [search]:
  /// [valueSearch], or none without [useEndgameSearch]; [calls]: the
  /// call thresholds (headless `v11:tichu=X` to try others); the rest is
  /// how it runs on this platform.
  static BotConfig config({
    required LoadedNet play,
    EndgameSearch? search = useEndgameSearch ? valueSearch : null,
    DefaultTichuCallStrategy calls = const DefaultTichuCallStrategy(),
    bool simdInference = false,
    PrefixScorerFactory? playScorer,
  }) => BotConfig(
    play: play,
    ruleSchupf: ruleSchupf,
    calls: calls,
    simdInference: simdInference,
    playScorer: playScorer,
    endgameSearch: search,
  );

  /// Passes by tichuengine.com's 2+HC Odd rule (`RuleSchupfStrategy`),
  /// not with [schupfAsset]; the search reads the partner's promise. Beat
  /// v11 with schupf v5 53.0 % (+47 a match).
  static const ruleSchupf = true;

  /// Trained play policy (rl/README.md): v10, schema v9 inputs.
  /// With [schupfAsset] and the belief search it beats the previous bot
  /// (v8 + schupf v4 + search <= 8) 63.7 %. Calls stay heuristic.
  static const playPolicyAsset = 'assets/bots/tichu_q_v10.safetensors';

  /// Learned schupf v5 (rl/schupf_calls/schupf_cf_train.py) on the extended candidate
  /// set: v10's, and `--ai=v11:schupf=net`. Not in the app ([ruleSchupf]).
  static const schupfAsset = 'assets/bots/tichu_schupf_v5.safetensors';
  static const schupfExtended = true;

  /// Card-location model (rl/value/belief_train.py, "Belief net" in
  /// rl/README.md): the endgame search re-deals its worlds with it instead
  /// of uniformly. Belief v2: trained on rule-schupf self-play, with the
  /// structure heads (bombs, high cards per player) that
  /// [WorldSampler.structured] reads. Held out, 0.815 nats per unseen card
  /// against 0.926 for v1 (uniform 0.971).
  static const beliefAsset = 'assets/bots/tichu_belief_v2.safetensors';

  /// The app bots search at decision time ([valueSearch], with the value
  /// net and the one-on-one solver). Flip to switch it off.
  static const useEndgameSearch = true;

  /// v10's decision-time endgame search and one-on-one solver
  /// (rl/README.md, "Search at decision time").
  ///
  /// Sequential halving with the net's prior (rl/FINDINGS.md): the same 56
  /// rollouts as the former 8 worlds x 7 actions, spent on the moves still
  /// in contention, a challenger only when it beats the net's move by a
  /// standard error. Beats the former search (same nets) 56.0 % ± 1.1,
  /// +86 per match (600 deals x 2). ~95 ms per searched decision on one
  /// native core.
  static const endgameSearch = EndgameSearch(
    maxCards: 12,
    solveOneOnOne: true,
    beliefWorlds: true,
    halvingBudget: 56,
    priorWeight: 1,
    minZ: 1,
  );

  /// The v11 AI (headless `--ai=v11`): the v10 nets with the search over
  /// the whole round, its rollouts cut after 8 actions and finished by
  /// this value net: the rank-token transformer `rk_td` (rl/README.md,
  /// "Value net"), trained on the rollout results and refined with
  /// TD(lambda = 0.8) targets. Beats v10 (with its search) 60.5 % ± 1.8,
  /// +139 per match, and 62.0 % ± 1.9, +155, on new deals (200 deals x 2
  /// each).
  static const valueAsset = 'assets/bots/tichu_value_v1.safetensors';

  /// Actions a v11 rollout plays before the value net finishes it.
  static const valueLeafAfter = 8;

  /// Deals its worlds with belief v2 and [WorldSampler.structured]: beats
  /// the previous v11 (belief v1, card by card) 60.1 % ± 1.1, +133 per
  /// match (600 deals x 2; belief v2 card by card: 57.4 %, +107).
  static const valueSearch = EndgameSearch(
    maxCards: 14,
    solveOneOnOne: true,
    beliefWorlds: true,
    sampler: WorldSampler.structured,
    halvingBudget: 56,
    priorWeight: 1,
    minZ: 1,
    leafAfter: valueLeafAfter,
  );
}
