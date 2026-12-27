part of 'headless.dart';

/// Plays the matches of a run and writes what its format asks for.
class _HeadlessSimulator {
  _HeadlessSimulator(
    this.config, {
    required this.random,
    required this.output,
    required this.ais,
    required this.isLearnerSeat,
  });

  final _Config config;
  final Random random;
  final IOSink? output;

  /// By seat.
  final List<TichuAi> ais;
  final bool Function(int seat) isLearnerSeat;

  /// Told every deal and every applied action (external bots' bridges).
  late final Set<TableObserver> observers = ais
      .whereType<TableObserver>()
      .toSet();

  _BcTransitionWriter? _bcWriter;

  /// The seats asked for a Tichu call before the schupf, in which round.
  final Set<int> _preSchupfDecided = {};
  var _preSchupfRound = -1;

  /// Whether the last action came from ε-exploration.
  var _explored = false;

  Future<void> run() async {
    for (var episode = 1; episode <= config.episodes; episode++) {
      await _runEpisode(config.episodeOffset + episode);
      // The game loop never yields to the event loop, so without this the
      // sink would buffer the whole run in memory.
      await output?.flush();
    }
  }

  Future<void> _runEpisode(int episode) async {
    final dealSeed = config.dealSeed;
    final engine = GameEngine(
      random: dealSeed == null ? random : Random(_mixSeed(dealSeed, episode)),
    );
    final state = engine.createGame(
      gameId: 'headless_episode_$episode',
      players: headlessPlayers,
      targetScore: config.targetScore,
    );
    _bcWriter = config.outputFormat == _OutputFormat.bcJsonl
        ? _BcTransitionWriter(output: output!, episode: episode)
        : null;
    String? abandoned;
    try {
      await _playEpisode(engine, state, episode);
    } on ExternalBotException catch (e) {
      // An external bot's move our rules forbid, or ours its engine
      // refuses: the game cannot go on (rl/eval/duel.py drops the deal).
      stderr.writeln('warning,episode_abandoned,$episode,$e');
      abandoned = e.message;
    }
    if (config.outputFormat == _OutputFormat.summary) {
      output!.writeln(
        jsonEncode(_summaryRow(episode, state, abandoned: abandoned)),
      );
    }
    _bcWriter?.emitEpisodeEnd(state.score);
  }

  Future<void> _playEpisode(
    GameEngine engine,
    GameEngineState state,
    int episode,
  ) async {
    final players = [
      for (var seat = 0; seat < 4; seat++) ais[seat].player(seat),
    ];
    final recorder =
        config.recordGames || config.outputFormat == _OutputFormat.records
        // The AI flags name each seat's AI in the records.
        ? _GameRecorder(
            ais: config.ai == null && config.opponentAi == null
                ? null
                : [for (final ai in ais) ai.name],
          )
        : null;
    var steps = 0;
    for (var round = 0; round < (config.rounds ?? 1 << 30); round++) {
      if (state.score.gameComplete) return;
      if (round > 0) engine.startNewRound(state);
      recorder?.startRound(state);
      for (final observer in observers) {
        await observer.roundStarted(state);
      }
      // How many cards everyone had when the first player went out.
      List<int>? cardsAtFirstOut;
      while (!state.score.roundComplete) {
        if (steps++ >= config.maxStepsPerEpisode) {
          throw StateError(
            'Episode $episode exceeded max steps '
            '(${config.maxStepsPerEpisode}).',
          );
        }
        final snapshot = GameSnapshot.of(state);
        final action = await _decide(state, snapshot, players);
        await _writePlay(state, snapshot, action, step: recorder?.step);
        recorder?.add(state, action);
        // The engine's rules, as in the app: a bot's illegal move is a bug
        // and stops the run (an external bot's is caught by its bridge).
        engine.applyAction(state, action);
        for (final observer in observers) {
          await observer.applied(state, action);
        }
        if (state.score.finishOrder.isNotEmpty) {
          cardsAtFirstOut ??= [for (final hand in state.hands) hand.length];
        }
      }
      if (recorder != null) {
        output!.writeln(jsonEncode(recorder.record(episode, state.score)));
      }
      _bcWriter?.emitRoundEnd(state, cardsAtFirstOut!);
    }
  }

  /// Writes the training row of [action], a play or pass, with its rollout
  /// labels when they are asked for.
  Future<void> _writePlay(
    GameEngineState state,
    GameSnapshot snapshot,
    GameAction action, {
    required int? step,
  }) async {
    final writer = _bcWriter;
    if (writer == null || action is! PlayTurnAction && action is! PassAction) {
      return;
    }
    _RolloutValues? rollouts;
    if (config.rolloutRate > 0) {
      // Only labelled rows are written.
      if (!isLearnerSeat(state.currentSeat) ||
          random.nextDouble() >= config.rolloutRate) {
        return;
      }
      rollouts = await _rolloutValues(state, snapshot, action);
      if (rollouts == null) return;
    }
    if (config.skipPlayRows) return;
    writer.emitPlay(
      snapshot,
      action,
      explored: _explored,
      step: step,
      rollouts: rollouts,
      describe: config.describe,
    );
  }

  /// SplitMix-style mix of (seed, episode) into a 32-bit Random seed.
  static int _mixSeed(int seed, int episode) {
    var z = (seed * 0x9E3779B1 + episode * 0x85EBCA77) & 0xFFFFFFFF;
    z = ((z ^ (z >> 16)) * 0x7FEB352D) & 0xFFFFFFFF;
    z = ((z ^ (z >> 15)) * 0x846CA68B) & 0xFFFFFFFF;
    return z ^ (z >> 16);
  }
}

/// The row of a match in `--format=summary`, which is what
/// `rl/eval/duel.py` consumes when it only needs win/loss totals.
/// [abandoned]: why the game stopped before its end (an external bot could
/// not go on, see `ExternalBotException`).
Map<String, Object?> _summaryRow(
  int episode,
  GameEngineState state, {
  String? abandoned,
}) => {
  'episode': episode,
  'team_one_total': state.score.teamOneTotal,
  'team_two_total': state.score.teamTwoTotal,
  'winner': state.score.winningTeam,
  'rounds': state.score.roundNumber,
  'finish_order': [
    for (final seat in state.score.finishOrder) state.players[seat].id,
  ],
  'done': state.score.gameComplete,
  'abandoned': ?abandoned,
};
