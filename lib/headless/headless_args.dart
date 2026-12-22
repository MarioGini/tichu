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
  final double epsilon;

  /// Points per logit when the policy team's play net draws its turns from
  /// a softmax (PPO self-play); null = argmax.
  final double? policyTemperature;

  /// Tichu call actor of the policy team (`rl/ppo/call_actor.py`); null =
  /// the call rules.
  final String? tichuActorPath;

  /// Grand Tichu call actor of the policy team; null = the call rules.
  final String? grandActorPath;

  /// The call actors draw its calls (PPO self-play) instead of calling when
  /// its logit is positive.
  final bool sampleCalls;
  final bool mixed;
  final bool swapTeams;
  final int episodeOffset;
  final int? dealSeed;
  final String? schupfNetPath;
  final bool schupfExtended;

  /// `--schupf-rule` / `--opponent-schupf-rule`: pass with the hand-written
  /// rule (`BotConfig.ruleSchupf`) instead of the schupf net.
  final bool schupfRule;
  final bool opponentSchupfRule;

  final bool opponentSchupfExtended;
  final bool schupfLabelExtended;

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
  final bool skipPlayRows;
  final bool counterfactualCalls;
  final double counterfactualRate;
  final String? counterfactualKind;
  final double? counterfactualMinLogit;
  final double rolloutRate;
  final int rolloutMaxActions;
  final bool describe;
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
  final String? beliefNetPath;

  /// The searching bot that also plays out the call labels.
  final String? callLabelAi;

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
    required this.epsilon,
    required this.policyTemperature,
    required this.tichuActorPath,
    required this.grandActorPath,
    required this.sampleCalls,
    required this.mixed,
    required this.swapTeams,
    required this.episodeOffset,
    required this.dealSeed,
    required this.schupfNetPath,
    required this.schupfExtended,
    this.schupfRule = false,
    this.opponentSchupfRule = false,
    required this.opponentSchupfExtended,
    required this.schupfLabelExtended,
    this.ai,
    this.opponentAi,
    this.playRowsPath,
    required this.recordGames,
    required this.schupfEpsilon,
    required this.skipPlayRows,
    required this.counterfactualCalls,
    required this.counterfactualRate,
    required this.counterfactualKind,
    required this.counterfactualMinLogit,
    required this.rolloutRate,
    required this.rolloutMaxActions,
    required this.describe,
    required this.simd,
    required this.nativeKernelPath,
    required this.nativeBf16,
    required this.schupfRolloutRate,
    required this.schupfCandidates,
    required this.schupfTemperature,
    required this.pimcWorlds,
    required this.beliefNetPath,
    required this.callLabelAi,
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
  String? schupfNetPath;
  var schupfExtended = false;
  var schupfRule = false;
  var opponentSchupfRule = false;
  var opponentSchupfExtended = false;
  var schupfLabelExtended = false;
  var schupfEpsilon = 0.0;
  var skipPlayRows = false;
  var counterfactualCalls = false;
  var counterfactualRate = 1.0;
  String? counterfactualKind;
  String? minLogitText;
  var rolloutRate = 0.0;
  var rolloutMaxActions = 12;
  var describe = false;
  var simd = true;
  String? nativeKernelPath;
  var nativeBf16 = false;
  var schupfRolloutRate = 0.0;
  var schupfCandidates = 16;
  var schupfTemperature = 1.0;
  var pimcWorlds = 0;
  String? callLabelAi;
  String? beliefNetPath;
  String? ai;
  String? opponentAi;
  String? playRowsPath;
  var recordGames = false;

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
    if (arg.startsWith('--rollout-rate=')) {
      final p = double.tryParse(arg.split('=').last);
      if (p != null && p >= 0 && p <= 1) rolloutRate = p;
      continue;
    }
    if (arg.startsWith('--rollout-max-actions=')) {
      final p = int.tryParse(arg.split('=').last);
      if (p != null && p >= 2) rolloutMaxActions = p;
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
    if (arg.startsWith('--belief-net=')) {
      beliefNetPath = arg.substring('--belief-net='.length);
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
    if (arg == '--record-games') {
      recordGames = true;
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
    if (arg.startsWith('--counterfactual-rate=')) {
      final p = double.tryParse(arg.split('=').last);
      if (p != null && p > 0 && p <= 1) counterfactualRate = p;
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
    if (arg.startsWith('--schupf-net=')) {
      schupfNetPath = arg.split('=').last;
      continue;
    }
    if (arg.startsWith('--schupf-epsilon=')) {
      final p = double.tryParse(arg.split('=').last);
      if (p != null && p >= 0 && p <= 1) schupfEpsilon = p;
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
          opponentSchupfRule ||
          playRowsPath != null)) {
    reject(
      '--opponent-ai brings its own nets and search: no --opponent-policy, '
      '--opponent-schupf-net, --opponent-schupf-rule or --play-rows with it',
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
  if (nativeBf16 && nativeKernelPath == null) {
    reject('--native-bf16 needs --native-kernel');
  }
  if (ai != null && (nnPolicyPath != null || opponentPolicyPath != null)) {
    reject(
      '--ai brings its own nets and search: no --nn-policy '
      'or --opponent-policy with it',
    );
  }
  if ((ai != null || opponentAi != null) &&
      (epsilon > 0 ||
          schupfEpsilon > 0 ||
          rolloutRate > 0 ||
          schupfRolloutRate > 0 ||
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
      (rolloutRate > 0 || schupfRolloutRate > 0 || counterfactualCalls)) {
    reject(
      '--format=records writes no training rows: --rollout-rate, '
      '--schupf-rollout-rate and --counterfactual-calls need '
      '--format=bc-jsonl',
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
  return _HeadlessConfig(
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
    epsilon: epsilon,
    policyTemperature: policyTemperature,
    tichuActorPath: tichuActorPath,
    grandActorPath: grandActorPath,
    sampleCalls: sampleCalls,
    mixed: mixed,
    swapTeams: swapTeams,
    episodeOffset: episodeOffset,
    dealSeed: dealSeed,
    schupfNetPath: schupfNetPath,
    schupfExtended: schupfExtended,
    schupfRule: schupfRule,
    opponentSchupfRule: opponentSchupfRule,
    opponentSchupfExtended: opponentSchupfExtended,
    schupfLabelExtended: schupfLabelExtended,
    ai: ai,
    opponentAi: opponentAi,
    playRowsPath: playRowsPath,
    recordGames: recordGames,
    schupfEpsilon: schupfEpsilon,
    skipPlayRows: skipPlayRows,
    counterfactualCalls: counterfactualCalls,
    counterfactualRate: counterfactualRate,
    counterfactualKind: counterfactualKind,
    counterfactualMinLogit: counterfactualMinLogit,
    rolloutRate: rolloutRate,
    rolloutMaxActions: rolloutMaxActions,
    describe: describe,
    simd: simd,
    nativeKernelPath: nativeKernelPath,
    nativeBf16: nativeBf16,
    schupfRolloutRate: schupfRolloutRate,
    schupfCandidates: schupfCandidates,
    schupfTemperature: schupfTemperature,
    pimcWorlds: pimcWorlds,
    beliefNetPath: beliefNetPath,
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
  stdout.writeln(
    '       [--nn-policy=model.safetensors] [--mixed]  (default: the shipped play net)',
  );
  stdout.writeln('       [--opponent-policy=model.safetensors] [--swap-teams]');
  stdout.writeln('       [--opponent-schupf-net=..]');
  stdout.writeln('       [--episode-offset=N] [--deal-seed=N]');
  stdout.writeln('       [--schupf-net=..] [--schupf-epsilon=p]');
  stdout.writeln('       [--skip-play-rows] [--describe]');
  stdout.writeln(
    '       [--counterfactual-calls] [--counterfactual-rate=p] '
    '[--counterfactual-kind=tichu|grand|pre] [--counterfactual-min-logit=X]',
  );
  stdout.writeln(
    '       [--pimc-worlds=N --belief-net=PATH] [--call-label-ai=SPEC]  '
    '(call labels: simulated, and played by a searching bot)',
  );
  stdout.writeln('       [--rollout-rate=p] [--rollout-max-actions=N]');
  stdout.writeln(
    '       [--schupf-extended] [--opponent-schupf-extended]  '
    '[--schupf-rule] [--opponent-schupf-rule]  '
    '(schupf candidates: partner may get a weak card)',
  );
  stdout.writeln(
    '       [--schupf-label-extended]  (only the schupf labels use them)',
  );
  stdout.writeln(
    '       [--record-games]  (bc-jsonl: a replayable record of every round)',
  );
  stdout.writeln('       [--no-simd]');
  stdout.writeln('       [--native-kernel=build/bin/libmlp_kernel.so]');
  stdout.writeln(
    '       [--native-bf16]  (transformer matrices on AMX; other dims than 32k: float32)',
  );
  stdout.writeln('       [--schupf-rollout-rate=p] [--schupf-candidates=N]');
  stdout.writeln(
    '       [--schupf-temperature=T]  (the candidates --schupf-net draws)',
  );
  stdout.writeln(
    '       [--ai=SPEC] [--opponent-ai=SPEC]  (whole AIs: $aiSpecHelp; '
    '--opponent-ai alone: the policy flags, no search, play that AI)',
  );
  stdout.writeln(
    '       [--play-rows=PATH]  (--ai: its searched decisions, play net rows)',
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
