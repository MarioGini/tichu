part of 'headless.dart';

class _HeadlessConfig {
  final int? seed;
  final int targetScore;
  final int? rounds;
  final int episodes;
  final int maxStepsPerEpisode;
  final String outputPath;
  final _HeadlessOutputFormat outputFormat;
  final bool showHelp;
  final bool includeTimestamps;
  final String? nnPolicyPath;
  final String? opponentPolicyPath;
  final String? opponentSchupfNetPath;
  final String? opponentTichuNetPath;
  final double epsilon;

  /// Points per logit when the policy team's play net draws its turns from
  /// a softmax (PPO self-play); null = argmax.
  final double? policyTemperature;

  /// Tichu call actor of the policy team (`rl/ppo/call_actor.py`); null =
  /// the call nets or the heuristic.
  final String? tichuActorPath;

  /// Grand Tichu call actor of the policy team; null = the call nets or
  /// the heuristic.
  final String? grandActorPath;

  /// The call actors draw its calls (PPO self-play) instead of calling when
  /// its logit is positive.
  final bool sampleCalls;
  final bool mixed;
  final bool swapTeams;
  final int episodeOffset;
  final int? dealSeed;
  final String? tichuNetPath;
  final String? grandNetPath;
  final double callEpsilon;
  final String? schupfNetPath;
  final String? preTichuNetPath;
  final HeuristicOptions heuristic;
  final HeuristicOptions opponentHeuristic;
  final StyleBias style;
  final StyleBias opponentStyle;
  final bool schupfExtended;

  /// `--schupf-rule` / `--opponent-schupf-rule`: pass with the hand-written
  /// rule (`BotConfig.ruleSchupf`) instead of the schupf net.
  final bool schupfRule;
  final bool opponentSchupfRule;

  /// The policy team's heuristic call thresholds (`--tichu-threshold`,
  /// `--tichu-threshold-vs-call`, `--grand-threshold`).
  final DefaultTichuCallStrategy calls;

  /// Partner-passing conventions of the two teams (`--partner-convention`).
  final PartnerConvention partnerConvention;
  final PartnerConvention opponentPartnerConvention;
  final bool opponentSchupfExtended;
  final bool schupfLabelExtended;
  final String? beliefNetPath;

  /// Perfect-information value net for truncated search rollouts
  /// (`--value-net`, `rl/value/value_train.py`).
  final String? valueNetPath;

  /// Whole AIs by name (`--ai`, `--opponent-ai`, see `ai_specs.dart`): the
  /// policy team plays [ai] and the other team [opponentAi] (or [ai]),
  /// each with its own nets and search.
  final String? ai;
  final String? opponentAi;

  /// Where [ai]'s searched decisions go as play net training rows
  /// (`--play-rows`, `play_rows.dart`); null = none.
  final String? playRowsPath;
  final bool recordGames;
  final double schupfEpsilon;
  final bool shadowHeuristic;
  final bool skipPlayRows;
  final bool counterfactualCalls;
  final double counterfactualRate;
  final String? counterfactualKind;
  final double? counterfactualMinLogit;
  final double rolloutRate;
  final int rolloutMaxActions;
  final int rolloutWorlds;
  final double sideRolloutRate;
  final int worldsMinCards;
  final int labelMaxCards;
  final String labelSeats;
  final bool describe;
  final List<HeuristicOptions> shadowVariants;
  final bool simd;

  /// The native play-net kernel (`kernels/build_native.sh`) to score with
  /// instead of the Dart scorers; null = Dart.
  final String? nativeKernelPath;

  /// Runs the transformer's matrices in bf16 on the AMX units
  /// (`--native-bf16`, with [nativeKernelPath]): faster on large batches,
  /// with bf16 rounding in the products.
  final bool nativeBf16;
  final double schupfRolloutRate;
  final int schupfCandidates;

  /// Temperature the schupf net's candidate passes are drawn at.
  final double schupfTemperature;
  final int pimcWorlds;

  /// The searching bot that also plays out the call labels.
  final String? callLabelAi;

  /// Endgame search for the policy / opponent team (null = off).
  final EndgameSearch? endgameSearch;
  final EndgameSearch? opponentEndgameSearch;

  const _HeadlessConfig({
    required this.seed,
    required this.targetScore,
    required this.rounds,
    required this.episodes,
    required this.maxStepsPerEpisode,
    required this.outputPath,
    required this.outputFormat,
    required this.showHelp,
    required this.includeTimestamps,
    required this.nnPolicyPath,
    required this.opponentPolicyPath,
    required this.opponentSchupfNetPath,
    required this.opponentTichuNetPath,
    required this.epsilon,
    required this.policyTemperature,
    required this.tichuActorPath,
    required this.grandActorPath,
    required this.sampleCalls,
    required this.mixed,
    required this.swapTeams,
    required this.episodeOffset,
    required this.dealSeed,
    required this.tichuNetPath,
    required this.grandNetPath,
    required this.callEpsilon,
    required this.schupfNetPath,
    required this.preTichuNetPath,
    required this.heuristic,
    required this.opponentHeuristic,
    required this.style,
    required this.opponentStyle,
    required this.schupfExtended,
    this.schupfRule = false,
    this.opponentSchupfRule = false,
    required this.partnerConvention,
    required this.calls,
    required this.opponentPartnerConvention,
    required this.opponentSchupfExtended,
    required this.schupfLabelExtended,
    required this.beliefNetPath,
    required this.valueNetPath,
    this.ai,
    this.opponentAi,
    this.playRowsPath,
    required this.recordGames,
    required this.schupfEpsilon,
    required this.shadowHeuristic,
    required this.skipPlayRows,
    required this.counterfactualCalls,
    required this.counterfactualRate,
    required this.counterfactualKind,
    required this.counterfactualMinLogit,
    required this.rolloutRate,
    required this.rolloutMaxActions,
    required this.rolloutWorlds,
    required this.sideRolloutRate,
    required this.worldsMinCards,
    required this.labelMaxCards,
    required this.labelSeats,
    required this.describe,
    required this.shadowVariants,
    required this.simd,
    required this.nativeKernelPath,
    required this.nativeBf16,
    required this.schupfRolloutRate,
    required this.schupfCandidates,
    required this.schupfTemperature,
    required this.pimcWorlds,
    required this.callLabelAi,
    this.endgameSearch,
    this.opponentEndgameSearch,
  });
}

enum _HeadlessOutputFormat { csv, bcJsonl, records, summary, none }

_HeadlessConfig _parseArgs(List<String> args) {
  int? seed;
  var targetScore = _defaultTargetScore;
  int? rounds;
  var outputPath = 'game.csv';
  var outputFormat = _HeadlessOutputFormat.csv;
  var episodes = _defaultEpisodes;
  var maxStepsPerEpisode = _defaultMaxStepsPerEpisode;
  var includeTimestamps = true;
  String? nnPolicyPath;
  String? opponentPolicyPath;
  String? opponentSchupfNetPath;
  String? opponentTichuNetPath;
  var outputProvided = false;
  var showHelp = false;
  var epsilon = 0.0;
  double? policyTemperature;
  String? tichuActorPath;
  String? grandActorPath;
  var sampleCalls = false;
  var mixed = false;
  var swapTeams = false;
  var episodeOffset = 0;
  int? dealSeed;
  String? tichuNetPath;
  String? grandNetPath;
  var callEpsilon = 0.0;
  String? schupfNetPath;
  String? preTichuNetPath;
  var heuristic = HeuristicOptions.latest;
  var opponentHeuristic = HeuristicOptions.latest;
  var style = StyleBias.none;
  var opponentStyle = StyleBias.none;
  var schupfExtended = false;
  var schupfRule = false;
  var opponentSchupfRule = false;
  var partnerConvention = PartnerConvention.none;
  var tichuThreshold = DefaultTichuCallStrategy.strengthThreshold;
  var tichuThresholdVsCall = DefaultTichuCallStrategy.strengthThresholdVsCall;
  var grandThreshold = DefaultTichuCallStrategy.grandThreshold;
  var opponentPartnerConvention = PartnerConvention.none;
  var opponentSchupfExtended = false;
  var schupfLabelExtended = false;
  var schupfEpsilon = 0.0;
  var shadowHeuristic = false;
  var skipPlayRows = false;
  var counterfactualCalls = false;
  var counterfactualRate = 1.0;
  String? counterfactualKind;
  String? minLogitText;
  var rolloutRate = 0.0;
  var rolloutMaxActions = 12;
  var rolloutWorlds = 1;
  var sideRolloutRate = 0.0;
  var worldsMinCards = 0;
  var labelMaxCards = 14;
  var labelSeats = 'policy';
  var describe = false;
  var shadowVariants = const <HeuristicOptions>[];
  var simd = true;
  String? nativeKernelPath;
  var nativeBf16 = false;
  var schupfRolloutRate = 0.0;
  var schupfCandidates = 16;
  var schupfTemperature = 1.0;
  var pimcWorlds = 0;
  String? callLabelAi;
  var endgameSearch = false;
  var opponentEndgameSearch = false;
  var endgameSolve = false;
  var opponentEndgameSolve = false;
  var solveBudget = 1000000;
  var solveMaxCards = 23;
  String? beliefNetPath;
  String? valueNetPath;
  String? ai;
  String? opponentAi;
  String? playRowsPath;
  var recordGames = false;
  var endgameBelief = false;
  var opponentEndgameBelief = false;
  const defaults = EndgameSearch();
  var endgameWorlds = defaults.worlds;
  var endgameMaxCards = defaults.maxCards;
  int? opponentEndgameMaxCards;
  var endgameMargin = defaults.margin;
  var endgameMaxActions = defaults.maxActions;
  var endgameMinBetter = defaults.minBetterWorlds;
  int? opponentEndgameMinBetter;
  var endgameBombStrata = false;
  bool? opponentEndgameBombStrata;
  var endgameExpectedValue = false;
  bool? opponentEndgameExpectedValue;
  int? opponentEndgameMaxActions;
  double? opponentEndgameMargin;
  var endgameHalving = 0;
  int? opponentEndgameHalving;
  var endgamePriorWeight = 0.0;
  var endgameMinZ = 0.0;
  double? opponentEndgamePriorWeight;
  double? opponentEndgameMinZ;
  int? endgameLeafAfter;
  int? opponentEndgameLeafAfter;
  var endgameMatchUtility = false;
  bool? opponentEndgameMatchUtility;

  for (final arg in args) {
    if (arg == '--help' || arg == '-h') {
      showHelp = true;
      continue;
    }
    if (arg.startsWith('--seed=')) {
      seed = int.tryParse(arg.split('=').last);
      continue;
    }
    if (arg.startsWith('--target-score=')) {
      targetScore = int.tryParse(arg.split('=').last) ?? _defaultTargetScore;
      continue;
    }
    if (arg.startsWith('--rounds=')) {
      final p = int.tryParse(arg.split('=').last);
      if (p != null && p > 0) rounds = p;
      continue;
    }
    if (arg.startsWith('--episodes=')) {
      final p = int.tryParse(arg.split('=').last);
      if (p != null && p > 0) episodes = p;
      continue;
    }
    if (arg.startsWith('--max-steps=')) {
      final p = int.tryParse(arg.split('=').last);
      if (p != null && p > 0) maxStepsPerEpisode = p;
      continue;
    }
    if (arg.startsWith('--format=')) {
      switch (arg.split('=').last) {
        case 'csv':
          outputFormat = _HeadlessOutputFormat.csv;
        case 'bc-jsonl':
          outputFormat = _HeadlessOutputFormat.bcJsonl;
        case 'records':
          outputFormat = _HeadlessOutputFormat.records;
        case 'summary':
          outputFormat = _HeadlessOutputFormat.summary;
        case 'none':
          outputFormat = _HeadlessOutputFormat.none;
      }
      continue;
    }
    if (arg == '--no-timestamps') {
      includeTimestamps = false;
      continue;
    }
    if (arg.startsWith('--output=')) {
      outputPath = arg.split('=').last;
      outputProvided = true;
      continue;
    }
    if (arg.startsWith('--epsilon=')) {
      final p = double.tryParse(arg.split('=').last);
      if (p != null && p >= 0 && p <= 1) epsilon = p;
      continue;
    }
    if (arg.startsWith('--policy-temperature=')) {
      policyTemperature = double.tryParse(arg.split('=').last) ?? double.nan;
      continue;
    }
    if (arg.startsWith('--tichu-actor=')) {
      tichuActorPath = arg.split('=').last;
      continue;
    }
    if (arg.startsWith('--grand-actor=')) {
      grandActorPath = arg.split('=').last;
      continue;
    }
    if (arg == '--sample-calls') {
      sampleCalls = true;
      continue;
    }
    if (arg.startsWith('--nn-policy=')) {
      nnPolicyPath = arg.split('=').last;
      continue;
    }
    if (arg.startsWith('--opponent-tichu-net=')) {
      opponentTichuNetPath = arg.split('=').last;
      continue;
    }
    if (arg.startsWith('--opponent-schupf-net=')) {
      opponentSchupfNetPath = arg.split('=').last;
      continue;
    }
    if (arg.startsWith('--opponent-policy=')) {
      opponentPolicyPath = arg.split('=').last;
      continue;
    }
    if (arg == '--mixed') {
      mixed = true;
      continue;
    }
    if (arg == '--swap-teams') {
      swapTeams = true;
      continue;
    }
    if (arg.startsWith('--episode-offset=')) {
      final p = int.tryParse(arg.split('=').last);
      if (p != null && p >= 0) episodeOffset = p;
      continue;
    }
    if (arg.startsWith('--tichu-net=')) {
      tichuNetPath = arg.split('=').last;
      continue;
    }
    if (arg.startsWith('--grand-net=')) {
      grandNetPath = arg.split('=').last;
      continue;
    }
    if (arg.startsWith('--counterfactual-rate=')) {
      final p = double.tryParse(arg.split('=').last);
      if (p != null && p > 0 && p <= 1) counterfactualRate = p;
      continue;
    }
    if (arg.startsWith('--rollout-rate=')) {
      final p = double.tryParse(arg.split('=').last);
      if (p != null && p >= 0 && p <= 1) rolloutRate = p;
      continue;
    }
    if (arg.startsWith('--side-rollout-rate=')) {
      final p = double.tryParse(arg.split('=').last);
      if (p != null && p >= 0 && p <= 1) sideRolloutRate = p;
      continue;
    }
    if (arg.startsWith('--rollout-worlds=')) {
      final k = int.tryParse(arg.split('=').last);
      if (k != null && k >= 1) rolloutWorlds = k;
      continue;
    }
    if (arg.startsWith('--worlds-min-cards=')) {
      final k = int.tryParse(arg.split('=').last);
      if (k != null && k >= 0) worldsMinCards = k;
      continue;
    }
    if (arg.startsWith('--label-max-cards=')) {
      final k = int.tryParse(arg.split('=').last);
      if (k != null && k >= 1) labelMaxCards = k;
      continue;
    }
    if (arg.startsWith('--rollout-max-actions=')) {
      final p = int.tryParse(arg.split('=').last);
      if (p != null && p >= 2) rolloutMaxActions = p;
      continue;
    }
    if (arg.startsWith('--label-seats=')) {
      final v = arg.split('=').last;
      if (v == 'policy' || v == 'opponent' || v == 'all') {
        labelSeats = v;
        continue;
      }
    }
    if (arg.startsWith('--shadow-heuristics=')) {
      // Variants separated by '|': log what each would play on labelled rows.
      shadowVariants = [
        for (final spec in arg.substring(arg.indexOf('=') + 1).split('|'))
          HeuristicOptions.parse(spec),
      ];
      continue;
    }
    if (arg.startsWith('--schupf-rollout-rate=')) {
      final p = double.tryParse(arg.split('=').last);
      if (p != null && p >= 0 && p <= 1) schupfRolloutRate = p;
      continue;
    }
    if (arg.startsWith('--call-label-ai=')) {
      callLabelAi = arg.substring('--call-label-ai='.length);
      continue;
    }
    if (arg.startsWith('--pimc-worlds=')) {
      final p = int.tryParse(arg.split('=').last);
      if (p != null && p >= 0) pimcWorlds = p;
      continue;
    }
    if (arg.startsWith('--schupf-temperature=')) {
      schupfTemperature = double.tryParse(arg.split('=').last) ?? 0;
      continue;
    }
    if (arg.startsWith('--schupf-candidates=')) {
      final p = int.tryParse(arg.split('=').last);
      if (p != null && p >= 2) schupfCandidates = p;
      continue;
    }
    if (arg == '--endgame-search') {
      endgameSearch = true;
      continue;
    }
    if (arg == '--endgame-solve') {
      endgameSolve = true;
      continue;
    }
    if (arg == '--opponent-endgame-solve') {
      opponentEndgameSolve = true;
      continue;
    }
    if (arg.startsWith('--ai=')) {
      ai = arg.substring('--ai='.length);
      continue;
    }
    if (arg.startsWith('--opponent-ai=')) {
      opponentAi = arg.substring('--opponent-ai='.length);
      continue;
    }
    if (arg.startsWith('--play-rows=')) {
      playRowsPath = arg.substring('--play-rows='.length);
      continue;
    }
    if (arg.startsWith('--value-net=')) {
      valueNetPath = arg.substring('--value-net='.length);
      continue;
    }
    if (arg.startsWith('--endgame-halving=')) {
      final k = int.tryParse(arg.split('=').last);
      if (k != null && k >= 0) endgameHalving = k;
      continue;
    }
    if (arg.startsWith('--opponent-endgame-halving=')) {
      final k = int.tryParse(arg.split('=').last);
      if (k != null && k >= 0) opponentEndgameHalving = k;
      continue;
    }
    if (arg.startsWith('--opponent-endgame-prior-weight=')) {
      final w = double.tryParse(arg.split('=').last);
      if (w != null && w >= 0) opponentEndgamePriorWeight = w;
      continue;
    }
    if (arg.startsWith('--opponent-endgame-min-z=')) {
      final z = double.tryParse(arg.split('=').last);
      if (z != null && z >= 0) opponentEndgameMinZ = z;
      continue;
    }
    if (arg.startsWith('--endgame-prior-weight=')) {
      final w = double.tryParse(arg.split('=').last);
      if (w != null && w >= 0) endgamePriorWeight = w;
      continue;
    }
    if (arg.startsWith('--endgame-min-z=')) {
      final z = double.tryParse(arg.split('=').last);
      if (z != null && z >= 0) endgameMinZ = z;
      continue;
    }
    if (arg.startsWith('--endgame-leaf-after=')) {
      final k = int.tryParse(arg.split('=').last);
      if (k != null && k >= 0) endgameLeafAfter = k;
      continue;
    }
    if (arg.startsWith('--opponent-endgame-leaf-after=')) {
      final k = int.tryParse(arg.split('=').last);
      if (k != null && k >= 0) opponentEndgameLeafAfter = k;
      continue;
    }
    if (arg == '--endgame-match-utility') {
      endgameMatchUtility = true;
      continue;
    }
    if (arg.startsWith('--opponent-endgame-match-utility=')) {
      opponentEndgameMatchUtility = arg.split('=').last == 'true';
      continue;
    }
    if (arg.startsWith('--opponent-endgame-margin=')) {
      final m = double.tryParse(arg.split('=').last);
      if (m != null && m >= 0) opponentEndgameMargin = m;
      continue;
    }
    if (arg.startsWith('--opponent-endgame-max-actions=')) {
      final k = int.tryParse(arg.split('=').last);
      if (k != null && k >= 2) opponentEndgameMaxActions = k;
      continue;
    }
    if (arg.startsWith('--belief-net=')) {
      beliefNetPath = arg.substring('--belief-net='.length);
      continue;
    }
    if (arg == '--record-games') {
      recordGames = true;
      continue;
    }
    if (arg == '--endgame-belief') {
      endgameBelief = true;
      continue;
    }
    if (arg == '--opponent-endgame-belief') {
      opponentEndgameBelief = true;
      continue;
    }
    if (arg.startsWith('--solve-max-cards=')) {
      final k = int.tryParse(arg.split('=').last);
      if (k != null && k >= 2) solveMaxCards = k;
      continue;
    }
    if (arg.startsWith('--solve-budget=')) {
      final k = int.tryParse(arg.split('=').last);
      if (k != null && k >= 1) solveBudget = k;
      continue;
    }
    if (arg == '--opponent-endgame-search') {
      opponentEndgameSearch = true;
      continue;
    }
    if (arg.startsWith('--endgame-worlds=')) {
      final k = int.tryParse(arg.split('=').last);
      if (k != null && k >= 1) endgameWorlds = k;
      continue;
    }
    if (arg.startsWith('--opponent-endgame-max-cards=')) {
      final k = int.tryParse(arg.split('=').last);
      if (k != null && k >= 1) opponentEndgameMaxCards = k;
      continue;
    }
    if (arg.startsWith('--endgame-max-cards=')) {
      final k = int.tryParse(arg.split('=').last);
      if (k != null && k >= 1) endgameMaxCards = k;
      continue;
    }
    if (arg.startsWith('--endgame-margin=')) {
      final m = double.tryParse(arg.split('=').last);
      if (m != null && m >= 0) endgameMargin = m;
      continue;
    }
    if (arg == '--endgame-expected-value') {
      endgameExpectedValue = true;
      continue;
    }
    if (arg.startsWith('--opponent-endgame-expected-value=')) {
      opponentEndgameExpectedValue = arg.split('=').last == 'true';
      continue;
    }
    if (arg == '--endgame-bomb-strata') {
      endgameBombStrata = true;
      continue;
    }
    if (arg.startsWith('--opponent-endgame-bomb-strata=')) {
      opponentEndgameBombStrata = arg.split('=').last == 'true';
      continue;
    }
    if (arg.startsWith('--endgame-min-better=')) {
      final k = int.tryParse(arg.split('=').last);
      if (k != null && k >= 1) endgameMinBetter = k;
      continue;
    }
    if (arg.startsWith('--opponent-endgame-min-better=')) {
      final k = int.tryParse(arg.split('=').last);
      if (k != null && k >= 1) opponentEndgameMinBetter = k;
      continue;
    }
    if (arg.startsWith('--endgame-max-actions=')) {
      final k = int.tryParse(arg.split('=').last);
      if (k != null && k >= 2) endgameMaxActions = k;
      continue;
    }
    if (arg.startsWith('--native-kernel=')) {
      nativeKernelPath = arg.substring('--native-kernel='.length);
      continue;
    }
    if (arg == '--native-bf16') {
      nativeBf16 = true;
      continue;
    }
    if (arg == '--no-simd') {
      simd = false;
      continue;
    }
    if (arg == '--describe') {
      describe = true;
      continue;
    }
    if (arg == '--counterfactual-calls') {
      counterfactualCalls = true;
      continue;
    }
    if (arg.startsWith('--counterfactual-kind=')) {
      counterfactualKind = arg.split('=').last;
      continue;
    }
    if (arg.startsWith('--counterfactual-min-logit=')) {
      minLogitText = arg.split('=').last;
      continue;
    }
    if (arg == '--skip-play-rows') {
      skipPlayRows = true;
      continue;
    }
    if (arg == '--shadow-heuristic') {
      shadowHeuristic = true;
      continue;
    }
    if (arg.startsWith('--heuristic=')) {
      heuristic = HeuristicOptions.parse(arg.substring(arg.indexOf('=') + 1));
      continue;
    }
    if (arg.startsWith('--tichu-threshold=') ||
        arg.startsWith('--tichu-threshold-vs-call=') ||
        arg.startsWith('--grand-threshold=')) {
      final v = double.tryParse(arg.split('=').last);
      if (v != null) {
        if (arg.startsWith('--tichu-threshold-vs-call=')) {
          tichuThresholdVsCall = v;
        } else if (arg.startsWith('--tichu-threshold=')) {
          tichuThreshold = v;
        } else {
          grandThreshold = v;
        }
        continue;
      }
    }
    if (arg.startsWith('--partner-convention=') ||
        arg.startsWith('--opponent-partner-convention=')) {
      final convention = PartnerConvention.tryParse(arg.split('=').last);
      if (convention != null) {
        if (arg.startsWith('--opponent-')) {
          opponentPartnerConvention = convention;
        } else {
          partnerConvention = convention;
        }
        continue;
      }
    }
    if (arg == '--schupf-rule') {
      schupfRule = true;
      continue;
    }
    if (arg == '--opponent-schupf-rule') {
      opponentSchupfRule = true;
      continue;
    }
    if (arg == '--schupf-extended') {
      schupfExtended = true;
      continue;
    }
    if (arg == '--schupf-label-extended') {
      schupfLabelExtended = true;
      continue;
    }
    if (arg == '--opponent-schupf-extended') {
      opponentSchupfExtended = true;
      continue;
    }
    if (arg.startsWith('--style=')) {
      style = StyleBias.parse(arg.substring(arg.indexOf('=') + 1));
      continue;
    }
    if (arg.startsWith('--opponent-style=')) {
      opponentStyle = StyleBias.parse(arg.substring(arg.indexOf('=') + 1));
      continue;
    }
    if (arg.startsWith('--opponent-heuristic=')) {
      opponentHeuristic = HeuristicOptions.parse(
        arg.substring(arg.indexOf('=') + 1),
      );
      continue;
    }
    if (arg.startsWith('--pre-tichu-net=')) {
      preTichuNetPath = arg.split('=').last;
      continue;
    }
    if (arg.startsWith('--schupf-net=')) {
      schupfNetPath = arg.split('=').last;
      continue;
    }
    if (arg.startsWith('--schupf-epsilon=')) {
      final p = double.tryParse(arg.split('=').last);
      if (p != null && p >= 0 && p <= 1) schupfEpsilon = p;
      continue;
    }
    if (arg.startsWith('--call-epsilon=')) {
      final p = double.tryParse(arg.split('=').last);
      if (p != null && p >= 0 && p <= 1) callEpsilon = p;
      continue;
    }
    if (arg.startsWith('--deal-seed=')) {
      dealSeed = int.tryParse(arg.split('=').last);
      continue;
    }
    stderr.writeln('Unknown argument: $arg');
    exitCode = 64;
    showHelp = true;
  }

  if (!outputProvided &&
      (outputFormat == _HeadlessOutputFormat.bcJsonl ||
          outputFormat == _HeadlessOutputFormat.records ||
          outputFormat == _HeadlessOutputFormat.summary)) {
    outputPath = 'game.jsonl';
  }

  EndgameSearch search({
    required bool solve,
    required bool belief,
    int? maxCards,
    int? minBetter,
    bool? bombStrata,
    bool? expectedValue,
    bool opponent = false,
  }) => EndgameSearch(
    beliefWorlds: belief,
    worlds: endgameWorlds,
    maxCards: maxCards ?? endgameMaxCards,
    margin: opponent ? opponentEndgameMargin ?? endgameMargin : endgameMargin,
    // The action cap is shared unless --opponent-endgame-max-actions is
    // given. The halving flags have independent twins, off by default for
    // the opponent: a duel sets them per side.
    maxActions: opponent
        ? opponentEndgameMaxActions ?? endgameMaxActions
        : endgameMaxActions,
    halvingBudget: opponent ? opponentEndgameHalving ?? 0 : endgameHalving,
    priorWeight: opponent
        ? opponentEndgamePriorWeight ?? 0
        : endgamePriorWeight,
    minZ: opponent ? opponentEndgameMinZ ?? 0 : endgameMinZ,
    leafAfter: opponent ? opponentEndgameLeafAfter : endgameLeafAfter,
    matchUtility: opponent
        ? opponentEndgameMatchUtility ?? false
        : endgameMatchUtility,
    partnerConvention: opponent ? opponentPartnerConvention : partnerConvention,
    minBetterWorlds: minBetter ?? endgameMinBetter,
    bombStrata: bombStrata ?? endgameBombStrata,
    expectedValue: expectedValue ?? endgameExpectedValue,
    solveOneOnOne: solve,
    solveBudget: solveBudget,
    solveMaxCards: solveMaxCards,
  );
  final policySearch = endgameSearch
      ? search(solve: endgameSolve, belief: endgameBelief)
      : null;
  final opponentSearch = opponentEndgameSearch
      ? search(
          solve: opponentEndgameSolve,
          belief: opponentEndgameBelief,
          maxCards: opponentEndgameMaxCards,
          minBetter: opponentEndgameMinBetter,
          bombStrata: opponentEndgameBombStrata,
          expectedValue: opponentEndgameExpectedValue,
          opponent: true,
        )
      : null;
  void reject(String message) {
    stderr.writeln(message);
    exitCode = 64;
    showHelp = true;
  }

  // --opponent-ai without --ai: the policy team plays the policy flags
  // (--nn-policy, --policy-temperature, --tichu-actor, ...) as a whole AI
  // against it, with no search (training against another AI).
  if (ai == null &&
      opponentAi != null &&
      (opponentPolicyPath != null ||
          opponentSchupfNetPath != null ||
          opponentTichuNetPath != null ||
          opponentSchupfRule ||
          valueNetPath != null ||
          policySearch != null ||
          opponentSearch != null ||
          playRowsPath != null)) {
    reject(
      '--opponent-ai brings its own nets and search: no --opponent-policy, '
      '--opponent-schupf-net, --opponent-tichu-net, --opponent-schupf-rule, '
      '--value-net, --endgame-search or --play-rows with it',
    );
  }
  if (schupfTemperature <= 0) {
    reject('--schupf-temperature needs a positive number');
  }
  if (ai != null && (schupfRule || opponentSchupfRule)) {
    reject(
      '--ai brings its own schupf: use schupf=rule in the AI spec, not '
      '--schupf-rule or --opponent-schupf-rule',
    );
  }
  if (ai == null && playRowsPath != null) {
    reject('--play-rows needs --ai');
  }
  if (policyTemperature != null && !(policyTemperature > 0)) {
    reject('--policy-temperature needs a positive number of points');
  }
  if (policyTemperature != null && nnPolicyPath == null) {
    reject('--policy-temperature needs --nn-policy');
  }
  if (sampleCalls &&
      tichuActorPath == null &&
      grandActorPath == null &&
      ai == null &&
      opponentAi == null) {
    reject('--sample-calls needs --tichu-actor, --grand-actor or an --ai');
  }
  if (grandActorPath != null && grandNetPath != null) {
    reject('--grand-actor and --grand-net both decide Grand Tichu calls');
  }
  if (tichuActorPath != null && tichuNetPath != null) {
    reject('--tichu-actor and --tichu-net both decide Tichu calls');
  }
  if (nativeBf16 && nativeKernelPath == null) {
    reject('--native-bf16 needs --native-kernel');
  }
  if (ai != null &&
      (nnPolicyPath != null ||
          opponentPolicyPath != null ||
          valueNetPath != null ||
          policySearch != null ||
          opponentSearch != null)) {
    reject(
      '--ai brings its own nets and search: no --nn-policy, '
      '--opponent-policy, --value-net or --endgame-search with it',
    );
  }
  if ((ai != null || opponentAi != null) &&
      (epsilon > 0 ||
          callEpsilon > 0 ||
          schupfEpsilon > 0 ||
          rolloutRate > 0 ||
          sideRolloutRate > 0 ||
          schupfRolloutRate > 0 ||
          counterfactualCalls ||
          shadowHeuristic ||
          outputFormat == _HeadlessOutputFormat.bcJsonl)) {
    reject(
      '--ai and --opponent-ai play the AIs as they are: no exploration, '
      'labels or '
      'bc-jsonl output',
    );
  }
  // A game with an external bot can be abandoned mid-round: only its
  // summary row and the records of its finished rounds are written.
  if ([ai, opponentAi].nonNulls.any(isExternalAiSpec) &&
      ((outputFormat != _HeadlessOutputFormat.summary &&
              outputFormat != _HeadlessOutputFormat.records) ||
          playRowsPath != null)) {
    reject(
      'external bots (dave-orr, tichubot) play duels: --format=summary or '
      'records, no --play-rows',
    );
  }
  // Records hold no training rows: labelling work there would be thrown away.
  if (outputFormat == _HeadlessOutputFormat.records &&
      (rolloutRate > 0 ||
          schupfRolloutRate > 0 ||
          sideRolloutRate > 0 ||
          counterfactualCalls)) {
    reject(
      '--format=records writes no training rows: --rollout-rate, '
      '--schupf-rollout-rate, --side-rollout-rate and --counterfactual-calls '
      'need --format=bc-jsonl',
    );
  }
  if (counterfactualKind != null &&
      !const {'tichu', 'grand', 'pre'}.contains(counterfactualKind)) {
    reject('--counterfactual-kind is tichu, grand or pre');
  }
  final counterfactualMinLogit = minLogitText == null
      ? null
      : double.tryParse(minLogitText);
  if (minLogitText != null && counterfactualMinLogit == null) {
    reject('--counterfactual-min-logit is not a number: $minLogitText');
  }
  if (recordGames &&
      outputFormat != _HeadlessOutputFormat.bcJsonl &&
      outputFormat != _HeadlessOutputFormat.records) {
    reject('--record-games needs --format=bc-jsonl (or use --format=records)');
  }
  if (valueNetPath == null &&
      (policySearch?.leafAfter != null || opponentSearch?.leafAfter != null)) {
    reject('--endgame-leaf-after needs --value-net');
  }
  for (final s in [?policySearch, ?opponentSearch]) {
    if (s.halvingBudget == 0 && (s.leafAfter != null || s.matchUtility)) {
      reject(
        '--endgame-leaf-after and --endgame-match-utility need '
        '--endgame-halving (or the --opponent- twins)',
      );
    }
  }
  // The convention is followed by the learned schupf only; without it the
  // partner's pass promises nothing.
  if (partnerConvention != PartnerConvention.none && schupfNetPath == null) {
    reject('--partner-convention needs --schupf-net');
  }
  if (opponentPartnerConvention != PartnerConvention.none &&
      opponentSchupfNetPath == null) {
    reject('--opponent-partner-convention needs --opponent-schupf-net');
  }
  return _HeadlessConfig(
    endgameSearch: policySearch,
    opponentEndgameSearch: opponentSearch,
    seed: seed,
    targetScore: targetScore,
    rounds: rounds,
    episodes: episodes,
    maxStepsPerEpisode: maxStepsPerEpisode,
    outputPath: outputPath,
    outputFormat: outputFormat,
    showHelp: showHelp,
    includeTimestamps: includeTimestamps,
    nnPolicyPath: nnPolicyPath,
    opponentPolicyPath: opponentPolicyPath,
    opponentSchupfNetPath: opponentSchupfNetPath,
    opponentTichuNetPath: opponentTichuNetPath,
    epsilon: epsilon,
    policyTemperature: policyTemperature,
    tichuActorPath: tichuActorPath,
    grandActorPath: grandActorPath,
    sampleCalls: sampleCalls,
    mixed: mixed,
    swapTeams: swapTeams,
    episodeOffset: episodeOffset,
    dealSeed: dealSeed,
    tichuNetPath: tichuNetPath,
    grandNetPath: grandNetPath,
    callEpsilon: callEpsilon,
    schupfNetPath: schupfNetPath,
    preTichuNetPath: preTichuNetPath,
    heuristic: heuristic,
    opponentHeuristic: opponentHeuristic,
    style: style,
    opponentStyle: opponentStyle,
    schupfExtended: schupfExtended,
    schupfRule: schupfRule,
    opponentSchupfRule: opponentSchupfRule,
    partnerConvention: partnerConvention,
    calls: DefaultTichuCallStrategy(
      tichuThreshold: tichuThreshold,
      tichuThresholdVsCall: tichuThresholdVsCall,
      grandTichuThreshold: grandThreshold,
    ),
    opponentPartnerConvention: opponentPartnerConvention,
    opponentSchupfExtended: opponentSchupfExtended,
    schupfLabelExtended: schupfLabelExtended,
    beliefNetPath: beliefNetPath,
    valueNetPath: valueNetPath,
    ai: ai,
    opponentAi: opponentAi,
    playRowsPath: playRowsPath,
    recordGames: recordGames,
    schupfEpsilon: schupfEpsilon,
    shadowHeuristic: shadowHeuristic,
    skipPlayRows: skipPlayRows,
    counterfactualCalls: counterfactualCalls,
    counterfactualRate: counterfactualRate,
    counterfactualKind: counterfactualKind,
    counterfactualMinLogit: counterfactualMinLogit,
    rolloutRate: rolloutRate,
    rolloutMaxActions: rolloutMaxActions,
    rolloutWorlds: rolloutWorlds,
    sideRolloutRate: sideRolloutRate,
    worldsMinCards: worldsMinCards,
    labelMaxCards: labelMaxCards,
    labelSeats: labelSeats,
    describe: describe,
    shadowVariants: shadowVariants,
    simd: simd,
    nativeKernelPath: nativeKernelPath,
    nativeBf16: nativeBf16,
    schupfRolloutRate: schupfRolloutRate,
    schupfCandidates: schupfCandidates,
    schupfTemperature: schupfTemperature,
    pimcWorlds: pimcWorlds,
    callLabelAi: callLabelAi,
  );
}

void _printUsage() {
  stdout.writeln('Headless Tichu automated-opponent runner');
  stdout.writeln('Usage: dart run lib/headless/headless.dart [--seed=N]');
  stdout.writeln('       [--target-score=N] [--rounds=N] [--episodes=N]');
  stdout.writeln('       [--max-steps=N]');
  stdout.writeln(
    '       [--format=csv|bc-jsonl|records|summary|none] [--output=path]  (records: only the game records, no training rows)',
  );
  stdout.writeln('       [--no-timestamps]');
  stdout.writeln('       [--nn-policy=model.safetensors] [--mixed]');
  stdout.writeln('       [--opponent-policy=model.safetensors] [--swap-teams]');
  stdout.writeln('       [--opponent-schupf-net=..] [--opponent-tichu-net=..]');
  stdout.writeln('       [--episode-offset=N] [--deal-seed=N]');
  stdout.writeln('       [--tichu-net=..] [--grand-net=..] [--call-epsilon=p]');
  stdout.writeln('       [--schupf-net=..] [--schupf-epsilon=p]');
  stdout.writeln('       [--pre-tichu-net=..]  (Tichu before the schupf)');
  stdout.writeln('       [--heuristic=latest,weight:value,...]');
  stdout.writeln('       [--opponent-heuristic=...]  (TurnScorer weights)');
  stdout.writeln(
    '       [--style=pass:P,spend:S,min-hand:N] [--opponent-style=...]',
  );
  stdout.writeln('       [--shadow-heuristic] [--skip-play-rows]');
  stdout.writeln(
    '       [--counterfactual-calls] [--counterfactual-rate=p] [--counterfactual-kind=K] [--counterfactual-min-logit=X]',
  );
  stdout.writeln('       [--rollout-rate=p] [--rollout-max-actions=N]');
  stdout.writeln('       [--rollout-worlds=K] [--worlds-min-cards=N]');
  stdout.writeln('       [--label-max-cards=N]  (label only small hands)');
  stdout.writeln(
    '       [--endgame-solve] [--opponent-endgame-solve] [--solve-budget=N]  '
    '(exact one-on-one endgames, with --endgame-search)',
  );
  stdout.writeln(
    '       [--schupf-extended] [--opponent-schupf-extended]  '
    '[--schupf-rule] [--opponent-schupf-rule]  '
    '(schupf candidates: partner may get a weak card)',
  );
  stdout.writeln(
    '       [--schupf-label-extended]  (only the schupf labels use them)',
  );
  stdout.writeln(
    '       [--belief-net=..] [--endgame-belief] [--opponent-endgame-belief]  '
    '(search worlds from the card-location model)',
  );
  stdout.writeln(
    '       [--record-games]  (bc-jsonl: a replayable record of every round)',
  );
  stdout.writeln('       [--side-rollout-rate=p]  (Dragon gift / wish labels)');
  stdout.writeln('       [--label-seats=policy|opponent|all] [--describe]');
  stdout.writeln('       [--shadow-heuristics=spec|spec|...] [--no-simd]');
  stdout.writeln('       [--native-kernel=build/bin/libmlp_kernel.so]');
  stdout.writeln(
    '       [--native-bf16]  (transformer matrices on AMX; other dims than 32k: float32)',
  );
  stdout.writeln('       [--schupf-rollout-rate=p] [--schupf-candidates=N]');
  stdout.writeln(
    '       [--schupf-temperature=T]  (the candidates --schupf-net draws)',
  );
  stdout.writeln('       [--endgame-search] [--opponent-endgame-search]');
  stdout.writeln('       [--endgame-worlds=8] [--endgame-max-cards=5]');
  stdout.writeln('       [--endgame-margin=10] [--endgame-max-actions=7]');
  stdout.writeln(
    '       [--endgame-min-better=1] [--opponent-endgame-min-better=N]  '
    '(worlds a deviation must strictly win)',
  );
  stdout.writeln(
    '       [--endgame-bomb-strata] [--opponent-endgame-bomb-strata=false]  '
    '(worlds with / without a bomb, weighted by its probability)',
  );
  stdout.writeln(
    '       [--endgame-expected-value] '
    '[--opponent-endgame-expected-value=false]  '
    '(decide by the weighted mean advantage alone)',
  );
  stdout.writeln(
    '       [--endgame-halving=N] [--opponent-endgame-halving=N]  '
    '(sequential halving with N rollouts per decision)',
  );
  stdout.writeln(
    '       [--opponent-endgame-margin=x] '
    '[--opponent-endgame-max-actions=N] [--endgame-prior-weight=w] '
    '[--endgame-min-z=z] [--opponent-endgame-prior-weight=w] '
    '[--opponent-endgame-min-z=z]',
  );
  stdout.writeln(
    '       [--ai=SPEC] [--opponent-ai=SPEC]  (whole AIs: $aiSpecHelp; '
    '--opponent-ai alone: the policy flags, no search, play that AI)',
  );
  stdout.writeln(
    '       [--play-rows=PATH]  (--ai: its searched decisions, play net rows)',
  );
  stdout.writeln(
    '       [--value-net=..] [--endgame-leaf-after=N] '
    '[--opponent-endgame-leaf-after=N]  '
    '(halving: truncated rollouts scored by the value net)',
  );
  stdout.writeln(
    '       [--endgame-match-utility] '
    '[--opponent-endgame-match-utility=false]  '
    '(halving: score in match-win probability)',
  );
  stdout.writeln(
    '       [--partner-convention=none|2hc-odd|parity] '
    '[--opponent-partner-convention=..]  '
    '(the partner pass promises high cards; the search keeps the promise)',
  );
  stdout.writeln(
    '       [--tichu-threshold=-0.1] [--tichu-threshold-vs-call=0.5] '
    '[--grand-threshold=5]  (heuristic calls of the policy team)',
  );
  stdout.writeln('       [--epsilon=0.1]');
  stdout.writeln(
    '       [--policy-temperature=T]  (the policy team draws its turns '
    'from softmax(points / T) of its play net; PPO self-play, rl/ppo/)',
  );
  stdout.writeln(
    '       [--tichu-actor=PATH] [--grand-actor=PATH] [--sample-calls]  '
    '(Tichu / Grand Tichu calls of the policy team from call actors, '
    'rl/ppo/call_actor.py; drawn with --sample-calls, which also draws '
    'the calls of --ai specs with tichu-actor= / grand-actor=)',
  );
}
