part of 'headless.dart';

enum _OutputFormat {
  bcJsonl('bc-jsonl'),
  records('records'),
  summary('summary'),
  none('none');

  _OutputFormat(this.flag);

  final String flag;
}

/// The command line; the fields' values are the defaults.
class _Config {
  int? seed;
  int targetScore = 1000;
  int? rounds;
  int episodes = 1;
  int maxStepsPerEpisode = 200000;
  String outputPath = 'game.jsonl';
  _OutputFormat outputFormat = _OutputFormat.records;
  bool showHelp = false;
  String? nnPolicyPath;
  String? opponentPolicyPath;
  String? opponentSchupfNetPath;
  double epsilon = 0;

  /// Points per logit when the policy team's play net draws its turns from
  /// a softmax (PPO self-play); null = argmax.
  double? policyTemperature;

  /// Tichu call actor of the policy team (`rl/ppo/call_actor.py`); null =
  /// the call rules.
  String? tichuActorPath;

  /// Grand Tichu call actor of the policy team; null = the call rules.
  String? grandActorPath;

  /// The call actors draw their calls (PPO self-play) instead of calling
  /// when their logit is positive.
  bool sampleCalls = false;

  /// The schupf net draws its passes (PPO self-play) instead of taking the
  /// best cards.
  bool sampleSchupf = false;

  /// Team 0 plays the policy, team 1 the opponent nets.
  bool mixed = false;

  /// The policy (or `--ai`) sits on the odd seats: duplicate evaluation
  /// replays the same deals with the teams swapped.
  bool swapTeams = false;

  /// Added to the episode numbers, so shards write globally unique ones.
  int episodeOffset = 0;

  /// Deals depend only on this seed and the episode, not on the bots'
  /// decisions (duplicate evaluation).
  int? dealSeed;
  String? schupfNetPath;

  /// The schupf choices include weak cards for the partner.
  bool schupfExtended = false;
  bool opponentSchupfExtended = false;

  /// Only the schupf labels do.
  bool schupfLabelExtended = false;

  /// The hand-written schupf rules instead of a net.
  bool schupfRule = false;
  bool opponentSchupfRule = false;

  /// Whole AIs ([aiSpecHelp]) that make every decision of a team.
  String? ai;
  String? opponentAi;

  /// Write a compact record of every round (bc-jsonl).
  bool recordGames = false;

  /// Probability of replacing a schupf selection with a random perturbation
  /// (exploration for training the schupf net).
  double schupfEpsilon = 0;

  /// Omit play and pass rows from bc-jsonl (schupf and round data only).
  bool skipPlayRows = false;

  /// Share of the learner seats' play decisions that get exact rollout
  /// values for every legal action (see `_Rollouts`). When positive, only
  /// labelled play rows are written.
  double rolloutRate = 0;
  int rolloutMaxActions = 12;

  /// Add a human-readable description of the position to labelled rows.
  bool describe = false;
  bool simd = true;

  /// The native play-net kernel (`kernels/build_native.sh`) to score with
  /// instead of the Dart scorers; null = Dart.
  String? nativeKernelPath;

  /// Runs the transformer's matrices in bf16 on the AMX units (with
  /// [nativeKernelPath]): faster on large batches, with bf16 rounding in
  /// the products.
  bool nativeBf16 = false;

  /// Share of schupf decisions labelled with exact candidate values.
  double schupfRolloutRate = 0;
  int schupfCandidates = 16;

  /// Whether the opponent team plays other nets than the policy team.
  bool get hasOpponent =>
      opponentPolicyPath != null || opponentSchupfNetPath != null || mixed;

  _Config(List<String> args) {
    for (final arg in args) {
      final equals = arg.indexOf('=');
      final (name, value) = equals < 0
          ? (arg, '')
          : (arg.substring(0, equals), arg.substring(equals + 1));
      try {
        _set(name, value);
      } on FormatException {
        _reject('Invalid argument: $arg');
      }
    }
    _check();
  }

  void _set(String name, String value) {
    switch (name) {
      case '--help' || '-h':
        showHelp = true;
      case '--seed':
        seed = int.parse(value);
      case '--target-score':
        targetScore = int.parse(value);
      case '--rounds':
        rounds = _count(value);
      case '--episodes':
        episodes = _count(value);
      case '--max-steps':
        maxStepsPerEpisode = _count(value);
      case '--format':
        outputFormat = _OutputFormat.values.firstWhere(
          (format) => format.flag == value,
          orElse: () => throw const FormatException(),
        );
      case '--output':
        outputPath = value;
      case '--epsilon':
        epsilon = _share(value);
      case '--policy-temperature':
        policyTemperature = double.parse(value);
      case '--tichu-actor':
        tichuActorPath = value;
      case '--grand-actor':
        grandActorPath = value;
      case '--sample-calls':
        sampleCalls = true;
      case '--sample-schupf':
        sampleSchupf = true;
      case '--nn-policy':
        nnPolicyPath = value;
      case '--opponent-policy':
        if (value.isNotEmpty) opponentPolicyPath = value;
      case '--opponent-schupf-net':
        opponentSchupfNetPath = value;
      case '--mixed':
        mixed = true;
      case '--swap-teams':
        swapTeams = true;
      case '--episode-offset':
        episodeOffset = int.parse(value);
      case '--deal-seed':
        dealSeed = int.parse(value);
      case '--rollout-rate':
        rolloutRate = _share(value);
      case '--rollout-max-actions':
        rolloutMaxActions = _count(value, min: 2);
      case '--schupf-rollout-rate':
        schupfRolloutRate = _share(value);
      case '--schupf-candidates':
        schupfCandidates = _count(value, min: 2);
      case '--ai':
        ai = value;
      case '--opponent-ai':
        opponentAi = value;
      case '--record-games':
        recordGames = true;
      case '--native-kernel':
        nativeKernelPath = value;
      case '--native-bf16':
        nativeBf16 = true;
      case '--no-simd':
        simd = false;
      case '--describe':
        describe = true;
      case '--skip-play-rows':
        skipPlayRows = true;
      case '--schupf-net':
        schupfNetPath = value;
      case '--schupf-epsilon':
        schupfEpsilon = _share(value);
      case '--schupf-rule':
        schupfRule = true;
      case '--opponent-schupf-rule':
        opponentSchupfRule = true;
      case '--schupf-extended':
        schupfExtended = true;
      case '--schupf-label-extended':
        schupfLabelExtended = true;
      case '--opponent-schupf-extended':
        opponentSchupfExtended = true;
      default:
        throw const FormatException();
    }
  }

  static int _count(String value, {int min = 1}) {
    final n = int.parse(value);
    return n >= min ? n : throw const FormatException();
  }

  static double _share(String value) {
    final p = double.parse(value);
    return p >= 0 && p <= 1 ? p : throw const FormatException();
  }

  void _reject(String message) {
    stderr.writeln(message);
    exitCode = 64;
    showHelp = true;
  }

  void _check() {
    final wholeAis = ai != null || opponentAi != null;
    // --opponent-ai without --ai: the policy team plays the policy flags
    // (--nn-policy, --policy-temperature, --tichu-actor, ...) as a whole AI
    // against it, with no search (training against another AI).
    if (ai == null &&
        opponentAi != null &&
        (opponentPolicyPath != null ||
            opponentSchupfNetPath != null ||
            opponentSchupfRule)) {
      _reject(
        '--opponent-ai brings its own nets and search: no --opponent-policy, '
        '--opponent-schupf-net or --opponent-schupf-rule with it',
      );
    }
    if (ai != null && (schupfRule || opponentSchupfRule)) {
      _reject(
        '--ai brings its own schupf: use schupf=rule in the AI spec, not '
        '--schupf-rule or --opponent-schupf-rule',
      );
    }
    if (policyTemperature case final points? when !(points > 0)) {
      _reject('--policy-temperature needs a positive number of points');
    }
    if (policyTemperature != null && nnPolicyPath == null) {
      _reject('--policy-temperature needs --nn-policy');
    }
    if (sampleCalls && tichuActorPath == null && grandActorPath == null) {
      _reject('--sample-calls needs --tichu-actor or --grand-actor');
    }
    if (sampleSchupf && schupfNetPath == null) {
      _reject('--sample-schupf needs --schupf-net');
    }
    if (nativeBf16 && nativeKernelPath == null) {
      _reject('--native-bf16 needs --native-kernel');
    }
    if (ai != null && (nnPolicyPath != null || opponentPolicyPath != null)) {
      _reject(
        '--ai brings its own nets and search: no --nn-policy '
        'or --opponent-policy with it',
      );
    }
    if (wholeAis &&
        (epsilon > 0 ||
            schupfEpsilon > 0 ||
            rolloutRate > 0 ||
            schupfRolloutRate > 0 ||
            outputFormat == _OutputFormat.bcJsonl)) {
      _reject(
        '--ai and --opponent-ai play the AIs as they are: no exploration, '
        'labels or bc-jsonl output',
      );
    }
    // A game with an external bot can be abandoned mid-round: only its
    // summary row and the records of its finished rounds are written.
    if ([ai, opponentAi].nonNulls.any(isExternalAiSpec) &&
        outputFormat != _OutputFormat.summary &&
        outputFormat != _OutputFormat.records) {
      _reject(
        'external bots (dave-orr, tichubot, rumoschilling, tate-kwon94) '
        'play duels: --format=summary or records',
      );
    }
    // Records hold no training rows: labelling work there would be thrown
    // away.
    if (outputFormat == _OutputFormat.records &&
        (rolloutRate > 0 || schupfRolloutRate > 0)) {
      _reject(
        '--format=records writes no training rows: --rollout-rate '
        'and --schupf-rollout-rate need --format=bc-jsonl',
      );
    }
    if (recordGames &&
        outputFormat != _OutputFormat.bcJsonl &&
        outputFormat != _OutputFormat.records) {
      _reject('--record-games needs --format=bc-jsonl (or --format=records)');
    }
  }
}

const _usage =
    '''
Headless Tichu automated-opponent runner
Usage: dart run lib/headless/headless.dart [--seed=N]
       [--target-score=N] [--rounds=N] [--episodes=N] [--max-steps=N]
       [--format=records|bc-jsonl|summary|none] [--output=path]
         (records: only the game records, no training rows)
       [--nn-policy=model.safetensors] [--mixed]
         (default: the shipped play net)
       [--opponent-policy=model.safetensors] [--swap-teams]
       [--opponent-schupf-net=..]
       [--episode-offset=N] [--deal-seed=N]
       [--schupf-net=..] [--schupf-epsilon=p] [--sample-schupf]
       [--skip-play-rows] [--describe]
       [--rollout-rate=p] [--rollout-max-actions=N]
       [--schupf-extended] [--opponent-schupf-extended]
       [--schupf-rule] [--opponent-schupf-rule]
         (schupf candidates: partner may get a weak card)
       [--schupf-label-extended]  (only the schupf labels use them)
       [--record-games]  (bc-jsonl: a replayable record of every round)
       [--no-simd]
       [--native-kernel=build/bin/libmlp_kernel.so]
       [--native-bf16]
         (transformer matrices on AMX; other dims than 32k: float32)
       [--schupf-rollout-rate=p] [--schupf-candidates=N]
       [--ai=SPEC] [--opponent-ai=SPEC]
         (whole AIs: $aiSpecHelp; --opponent-ai alone: the policy flags, no
         search, play that AI)
       [--epsilon=0.1]
       [--policy-temperature=T]
         (the policy team draws its turns from softmax(points / T) of its
         play net; PPO self-play, rl/ppo/)
       [--tichu-actor=PATH] [--grand-actor=PATH] [--sample-calls]
         (Tichu / Grand Tichu calls of the policy team from call actors,
         rl/ppo/call_actor.py; drawn with --sample-calls)''';
