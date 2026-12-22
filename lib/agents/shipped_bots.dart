import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/halving_search.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/nn/schupf_net.dart';
import 'package:tichu/agents/nn/tichu_call_actor.dart';
import 'package:tichu/agents/tichu_call_strategy.dart';

/// The shipped bots: the assets and settings the app plays with
/// (`AppBots`): v12, [config] with [search] and the value net
/// [valueAsset]. The former bots' parts are here too: [v11] and
/// [endgameSearch], v10's search. Plain Dart, so the headless runner builds
/// the same bots (`--ai=v12`, `v11`, `v10`).
abstract final class ShippedBots {
  /// The shipped bot (v12) around its nets: [play] ([playPolicyAsset]),
  /// [schupfNet] ([schupfNetAsset]) and the call actors [tichuActor]
  /// ([tichuActorAsset]) and [grandActor] ([grandActorAsset]): the one
  /// definition the app (`AppBots`, its search workers) and the headless
  /// `--ai=v12` build, so a duel against `v12` is a duel against the app.
  /// Rollout bots (no [search]) play after the schupf and the Grand Tichu
  /// calls and need neither net. The rest is how it runs on this platform.
  static BotConfig config({
    required LoadedNet play,
    required TichuCallActor tichuActor,
    TichuCallActor? grandActor,
    SchupfNet? schupfNet,
    EndgameSearch? search = useEndgameSearch ? ShippedBots.search : null,
    bool simdInference = false,
    PrefixScorerFactory? playScorer,
  }) => BotConfig(
    play: play,
    schupfNet: schupfNet,
    tichuActor: tichuActor,
    grandActor: grandActor,
    simdInference: simdInference,
    playScorer: playScorer,
    endgameSearch: search,
  );

  /// The former shipped bot (v11): [v11PlayPolicyAsset], heuristic calls and
  /// tichuengine.com's 2+HC Odd passes (`RuleSchupfStrategy`), whose promise
  /// the search reads. That schupf beat v11 with [schupfAsset] 53.0 % (+47 a
  /// match). [calls]: headless `v11:tichu=X`.
  static BotConfig v11({
    required LoadedNet play,
    EndgameSearch? search = valueSearch,
    DefaultTichuCallStrategy calls = const DefaultTichuCallStrategy(),
    bool simdInference = false,
    PrefixScorerFactory? playScorer,
  }) => BotConfig(
    play: play,
    ruleSchupf: true,
    calls: calls,
    simdInference: simdInference,
    playScorer: playScorer,
    endgameSearch: search,
  );

  /// The play net: v10's, trained on by PPO self-play (rl/ppo).
  static const playPolicyAsset = 'assets/bots/tichu_q_ppo2.safetensors';

  /// The schupf net ([SchupfNet]: any card to anyone).
  static const schupfNetAsset = 'assets/bots/tichu_schupf_net.safetensors';

  /// The Tichu and Grand Tichu call actors ([TichuCallActor]).
  static const tichuActorAsset = 'assets/bots/tichu_call_v12.safetensors';
  static const grandActorAsset = 'assets/bots/tichu_grand_v12.safetensors';

  /// Trained play policy (rl/README.md): v10, schema v9 inputs.
  /// With [schupfAsset] and the belief search it beats the previous bot
  /// (v8 + schupf v4 + search <= 8) 63.7 %.
  static const v11PlayPolicyAsset = 'assets/bots/tichu_q_v10.safetensors';

  /// Learned schupf v5 (rl/schupf_calls/schupf_cf_train.py) on the extended candidate
  /// set: v10's, and `--ai=v11:schupf=net`. Not in the app.
  static const schupfAsset = 'assets/bots/tichu_schupf_v5.safetensors';
  static const schupfExtended = true;

  /// Card-location model (rl/value/belief_train.py, "Belief net" in
  /// rl/README.md): the endgame search re-deals its worlds with it instead
  /// of uniformly. Belief v2: trained on rule-schupf self-play, with the
  /// structure heads (bombs, high cards per player) that
  /// [WorldSampler.structured] reads. Held out, 0.815 nats per unseen card
  /// against 0.926 for v1 (uniform 0.971). For bots that pass by a rule: on
  /// games with the schupf net it is worse (1.054) than uniform (0.945).
  static const ruleBeliefAsset = 'assets/bots/tichu_belief_v2.safetensors';

  /// Belief v4: v2 trained on with games of the [schupfNetAsset] bots
  /// (0.818 there). Its first version alone (v3, fewer games, 0.829) beat
  /// v12 with v2 58.1 % ± 1.5, +130 ± 18 per match (400 deals x 2). A
  /// belief net reads the passes, so retrain it whenever the schupf changes.
  static const beliefAsset = 'assets/bots/tichu_belief_v4.safetensors';

  /// The app bots search at decision time ([search], with the value net and the one-on-one solver). Flip to switch it off.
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

  /// v12's search: v11's, with the PPO play net's scores standardised as
  /// its prior ([PriorScale.standardized]), since they are not points.
  ///
  /// Twice v11's rollouts, and half the prior weight that suited the old
  /// belief: with [beliefAsset] v4 instead of v3 53.4 % ± 1.4, +56 ± 16 per
  /// match (400 fresh deals x 2, the three changes together).
  ///
  /// It also decides the Tichu call: 64 worlds played out with and without
  /// it, mixed with the call actor's logit (weights fitted on 20 000
  /// decisions, rl/FINDINGS.md). Against the actor alone 53.2 % ± 1.3,
  /// +56 ± 14 per match (400 fresh deals x 2), after 49.2 % ± 1.7,
  /// -19 ± 20, on 200 others: about +31 ± 11 in all.
  static const search = EndgameSearch(
    maxCards: 14,
    solveOneOnOne: true,
    beliefWorlds: true,
    sampler: WorldSampler.structured,
    halvingBudget: 112,
    priorWeight: 4,
    priorScale: PriorScale.standardized,
    callWorlds: 64,
    callLogitWeight: 4.5,
    callBias: -35,
    minZ: 1,
    leafAfter: valueLeafAfter,
  );
}
