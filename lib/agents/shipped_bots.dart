import 'package:tichu/agents/endgame_search.dart';

/// The shipped bots: the assets and settings the app plays with
/// (`AppBots`): v11, the play and schupf nets with [valueSearch] and the
/// value net [valueAsset]. [endgameSearch] is v10's search (headless
/// `--ai=v10`). Plain Dart, so tools can build the same bots.
abstract final class ShippedBots {
  /// Trained play policy (rl/README.md): v10, schema v9 inputs.
  /// With [schupfAsset] and the belief search it beats the previous bot
  /// (v8 + schupf v4 + search <= 8) 63.7 %. Calls stay heuristic.
  static const playPolicyAsset = 'assets/bots/tichu_q_v10.safetensors';

  /// Learned schupf v5 (rl/schupf_cf_train.py) on the extended candidate
  /// set.
  static const schupfAsset = 'assets/bots/tichu_schupf_v5.safetensors';
  static const schupfExtended = true;

  /// Card-location model (rl/belief_train.py): the endgame search re-deals
  /// its worlds with it instead of uniformly.
  static const beliefAsset = 'assets/bots/tichu_belief_v1.safetensors';

  /// The app bots search at decision time ([valueSearch], with the value
  /// net and the one-on-one solver). Flip to switch it off.
  static const useEndgameSearch = true;

  /// v10's decision-time endgame search and one-on-one solver
  /// (rl/README.md, "Search at decision time").
  ///
  /// Sequential halving with the net's prior (rl/THEORY.md): the same 56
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

  static const valueSearch = EndgameSearch(
    maxCards: 14,
    solveOneOnOne: true,
    beliefWorlds: true,
    halvingBudget: 56,
    priorWeight: 1,
    minZ: 1,
    leafAfter: valueLeafAfter,
  );
}
