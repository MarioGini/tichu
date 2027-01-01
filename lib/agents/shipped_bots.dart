import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/halving_search.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/nn/play_trunk.dart';
import 'package:tichu/agents/nn/schupf_net.dart';
import 'package:tichu/agents/nn/tichu_call_actor.dart';

/// The shipped bot: the assets and settings the app plays with
/// (`AppBots`): v12, [config] with [valueSearch] and the value net
/// [valueAsset].
/// Plain Dart, so the headless runner builds the same bot (`--ai=v12`).
abstract final class ShippedBots {
  /// The shipped bot (v12) around its nets: [play] ([playPolicyAsset]),
  /// [schupfNet] ([schupfNetAsset]), [tichuActor] ([tichuActorAsset]) and
  /// [grandActor] ([grandActorAsset]): the one definition the app
  /// (`AppBots`) and the headless `--ai=v12` build, so a duel against `v12`
  /// is a duel against the app. Rollouts start after the schupf and the
  /// Grand Tichu calls: their bots need neither net. [search]:
  /// [valueSearch], or none without [useEndgameSearch]; the rest is how it
  /// runs on this platform.
  static BotConfig config({
    required LoadedNet play,
    required TichuCallActor tichuActor,
    TichuCallActor? grandActor,
    SchupfNet? schupfNet,
    EndgameSearch? search = useEndgameSearch ? valueSearch : null,
    bool simdInference = false,
    PrefixScorerFactory? playScorer,
    TrunkRunnerFactory? playTrunk,
  }) => BotConfig(
    play: play,
    schupfNet: schupfNet,
    tichuActor: tichuActor,
    grandActor: grandActor,
    simdInference: simdInference,
    playScorer: playScorer,
    playTrunk: playTrunk,
    endgameSearch: search,
  );

  /// The play net, trained by PPO self-play (rl/ppo).
  static const playPolicyAsset = 'assets/bots/tichu_q_ppo4.safetensors';

  /// The schupf net ([SchupfNet]: any card to anyone).
  static const schupfNetAsset = 'assets/bots/tichu_schupf_ppo1.safetensors';

  /// The Tichu and Grand Tichu call actors ([TichuCallActor]).
  static const tichuActorAsset = 'assets/bots/tichu_call_ppo1.safetensors';
  static const grandActorAsset = 'assets/bots/tichu_grand_ppo1.safetensors';

  /// Card-location model (rl/value/belief_train.py, "Belief net" in
  /// rl/README.md): the search re-deals its worlds with it instead of
  /// uniformly. It reads the passes: retrain it when the schupf changes
  /// (that was worth +130 points per match).
  static const beliefAsset = 'assets/bots/tichu_belief_v8.safetensors';

  /// The app bots search at decision time ([valueSearch], with the value
  /// net and the one-on-one solver). Flip to switch it off.
  static const useEndgameSearch = true;

  /// The value net that finishes the search's rollouts: a rank-token
  /// transformer (rl/README.md, "Value net").
  static const valueAsset = 'assets/bots/tichu_value_v3.safetensors';

  /// The search, over the whole round, its rollouts cut after 8 actions.
  /// The prior is standardised: a PPO net's scores are not points. Twice
  /// the rollouts take twice the time for about 2 % more wins
  /// (rl/FINDINGS.md).
  static const valueSearch = EndgameSearch(
    maxCards: 14,
    solveOneOnOne: true,
    beliefWorlds: true,
    sampler: WorldSampler.hands,
    halvingBudget: 56,
    priorWeight: 4,
    priorScale: PriorScale.standardized,
    minZ: 1,
    leafAfter: 8,
  );
}
