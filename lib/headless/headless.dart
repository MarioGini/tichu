import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/heuristic_options.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/agents/legal_play_guard.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/nn_schupf_strategy.dart';
import 'package:tichu/agents/nn/nn_tichu_call_strategy.dart';
import 'package:tichu/agents/nn/policy_sampling.dart';
import 'package:tichu/agents/nn/schupf_net.dart';
import 'package:tichu/agents/nn/style_bias.dart';
import 'package:tichu/agents/nn/tichu_call_actor.dart';
import 'package:tichu/agents/nn/value_transformer.dart';
import 'package:tichu/agents/partner_convention.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/agents/smart_ai_agent.dart';
import 'package:tichu/agents/table_relationships.dart';
import 'package:tichu/agents/tichu_ai.dart';
import 'package:tichu/agents/tichu_call_strategy.dart';
import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/player_agent.dart';
import 'package:tichu/game/scoring/score_data.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/game/simulation.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';
import 'package:tichu/game/turn/move_generator.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/wish_logic.dart';
import 'package:tichu/headless/ai_specs.dart';
import 'package:tichu/headless/external_ai.dart';
import 'package:tichu/headless/native_mlp_kernel.dart';
import 'package:tichu/headless/native_transformer_kernel.dart';
import 'package:tichu/headless/play_rows.dart';
import 'package:tichu/headless/recorded_games.dart';

part 'bc_action_encoding.dart';
part 'bc_transition_writer.dart';
part 'csv_event_writer.dart';
part 'headless_args.dart';
part 'headless_decisions.dart';
part 'headless_exploration.dart';
part 'headless_game_records.dart';
part 'headless_rollouts.dart';
part 'headless_schupf_labels.dart';
part 'headless_side_labels.dart';
part 'headless_simulator.dart';
part 'headless_worlds.dart';
part 'summary_writer.dart';

const _defaultTargetScore = 1000;
const _defaultEpisodes = 1;
const _defaultMaxStepsPerEpisode = 200000;

Future<void> main(List<String> args) async {
  final config = _parseArgs(args);
  if (config.showHelp) {
    _printUsage();
    return;
  }

  final outputSink = config.outputFormat == _HeadlessOutputFormat.none
      ? null
      : File(config.outputPath).openWrite();

  final random = config.seed == null ? Random() : Random(config.seed);

  // The policy team uses every learned component given on the command line;
  // the opponent team uses --opponent-policy for play (or the heuristic) and
  // heuristic calls / schupf.
  final nativeKernelPath = config.nativeKernelPath;
  final kernel = nativeKernelPath == null
      ? null
      : NativeMlpKernel.open(nativeKernelPath);
  final playScorer = kernel?.scorer;
  final schupfScorer = kernel?.columnScorer;
  final transformerKernel = nativeKernelPath == null
      ? null
      : NativeTransformerKernel.open(
          nativeKernelPath,
          precision: config.nativeBf16
              ? TransformerPrecision.bf16
              : TransformerPrecision.fp32,
        );
  if (transformerKernel != null &&
      !transformerKernel.supports(transformerKernel.precision)) {
    stderr.writeln('--native-bf16: this CPU or kernel build has no AMX bf16');
    exit(64);
  }
  final transformerEncoder = transformerKernel?.encoder;
  // --schupf-net: the schupf net ([SchupfNet]) or a candidate scorer.
  final loadedSchupf = await _loadNet(config.schupfNetPath);
  final schupfNet = loadedSchupf != null && SchupfNet.fits(loadedSchupf.network)
      ? SchupfNet(loadedSchupf.network)
      : null;
  final policyConfig = BotConfig(
    play: await _loadNet(config.nnPolicyPath),
    tichu: await _loadNet(config.tichuNetPath),
    grandTichu: await _loadNet(config.grandNetPath),
    preSchupfTichu: await _loadNet(config.preTichuNetPath),
    schupf: schupfNet == null ? loadedSchupf : null,
    schupfNet: schupfNet,
    heuristicOptions: config.heuristic,
    simdInference: config.simd,
    playScorer: playScorer,
    schupfScorer: schupfScorer,
    style: config.style,
    schupfExtended: config.schupfExtended,
    ruleSchupf: config.schupfRule,
    partnerConvention: config.partnerConvention,
    calls: config.calls,
    playSampling: switch (config.policyTemperature) {
      final double t => PolicySampling(temperature: t, random: random),
      null => null,
    },
    tichuActor: switch (config.tichuActorPath) {
      final String path => TichuCallActor.fromBytes(
        await File(path).readAsBytes(),
      ),
      null => null,
    },
    grandActor: switch (config.grandActorPath) {
      final String path => TichuCallActor.fromBytes(
        await File(path).readAsBytes(),
      ),
      null => null,
    },
    callSampling: config.sampleCalls ? random : null,
  );
  final opponentPolicy = await _loadNet(config.opponentPolicyPath);
  final policyFactory = policyConfig
      .withEndgameSearch(config.endgameSearch)
      .build;
  final opponentSchupf = await _loadNet(config.opponentSchupfNetPath);
  final opponentTichu = await _loadNet(config.opponentTichuNetPath);
  final opponentConfig = BotConfig(
    play: opponentPolicy,
    schupf: opponentSchupf,
    tichu: opponentTichu,
    heuristicOptions: config.opponentHeuristic,
    simdInference: config.simd,
    playScorer: playScorer,
    schupfScorer: schupfScorer,
    style: config.opponentStyle,
    schupfExtended: config.opponentSchupfExtended,
    ruleSchupf: config.opponentSchupfRule,
    partnerConvention: config.opponentPartnerConvention,
  );
  final opponentFactory = opponentConfig
      .withEndgameSearch(config.opponentEndgameSearch)
      .build;

  final PlayerAgent Function(String, int) agentFactory;
  // The bots that play the endgame-search rollouts: the same bots, plain.
  final PlayerAgent Function(String, int) plainFactory;
  // Whole AIs (--ai): each team plays its own, nets and search included;
  // --swap-teams seats [ai] on the odd seats as in the duels below.
  final aiSpec = config.ai;
  final playRowsSink = switch (config.playRowsPath) {
    final String path => File(path).openWrite(),
    null => null,
  };
  final playRows = playRowsSink == null ? null : PlayRowsWriter(playRowsSink);
  TichuAi load(String spec, {bool rows = false}) => loadAi(
    spec,
    playScorer: playScorer,
    schupfScorer: schupfScorer,
    simd: config.simd,
    transformerEncoder: transformerEncoder,
    // Rows of the --ai side only.
    onSearched: rows ? playRows?.add : null,
    // --sample-calls: every call actor in the game draws its calls.
    callSampling: config.sampleCalls ? random : null,
  );
  final ais = switch ((aiSpec, config.opponentAi)) {
    (final String spec, final opponent) => [
      load(spec, rows: true),
      load(opponent ?? spec),
    ],
    // --opponent-ai alone: the policy flags against that AI.
    (null, final String opponent) => [
      BotAi('policy', policyConfig),
      load(opponent),
    ],
    (null, null) => null,
  };
  TichuAi aiAt(int seat) => ais![seat.isEven != config.swapTeams ? 0 : 1];
  if (ais != null) {
    // The AIs make every decision (_HeadlessSimulator.aiPlayer).
    agentFactory = plainFactory = (playerId, seat) =>
        throw StateError('--ai seats play through their AI');
  } else if (opponentPolicy != null ||
      opponentSchupf != null ||
      config.opponentSchupfRule ||
      config.mixed) {
    plainFactory = (playerId, seat) => seat.isEven != config.swapTeams
        ? policyConfig.build(playerId)
        : opponentConfig.build(playerId);
    // Self-play / mixed mode: team0 (even seats) plays the loaded policy,
    // team1 (odd seats) plays the frozen opponent policy (or the heuristic).
    // --swap-teams flips this so duplicate evaluation can replay the same
    // deals with the policy on the other seats.
    agentFactory = (playerId, seat) => seat.isEven != config.swapTeams
        ? policyFactory(playerId)
        : opponentFactory(playerId);
  } else {
    agentFactory = (playerId, _) => policyFactory(playerId);
    plainFactory = (playerId, _) => policyConfig.build(playerId);
  }

  final simulator = _HeadlessSimulator(
    random: random,
    targetScore: config.targetScore,
    roundsLimit: config.rounds,
    episodes: config.episodes,
    maxStepsPerEpisode: config.maxStepsPerEpisode,
    outputFormat: config.outputFormat,
    output: outputSink,
    includeTimestamps: config.includeTimestamps,
    epsilon: config.epsilon,
    agentFactory: agentFactory,
    episodeOffset: config.episodeOffset,
    dealSeed: config.dealSeed,
    callEpsilon: config.callEpsilon,
    schupfEpsilon: config.schupfEpsilon,
    shadowHeuristic: config.shadowHeuristic,
    skipPlayRows: config.skipPlayRows,
    counterfactualCalls: config.counterfactualCalls,
    counterfactualRate: config.counterfactualRate,
    counterfactualKind: config.counterfactualKind,
    counterfactualMinLogit: config.counterfactualMinLogit,
    rolloutRate: config.rolloutRate,
    rolloutMaxActions: config.rolloutMaxActions,
    rolloutWorlds: config.rolloutWorlds,
    sideRolloutRate: config.sideRolloutRate,
    worldsMinCards: config.worldsMinCards,
    labelMaxCards: config.labelMaxCards,
    // Which seats get rollout labels: by default the policy team when it
    // plays a different opponent (--mixed / --opponent-policy), else all.
    isLearnerSeat:
        (opponentPolicy != null || opponentSchupf != null || config.mixed) &&
            config.labelSeats != 'all'
        ? (seat) =>
              (seat.isEven != config.swapTeams) ==
              (config.labelSeats == 'policy')
        : (_) => true,
    describe: config.describe,
    shadowVariants: config.shadowVariants,
    schupfRolloutRate: config.schupfRolloutRate,
    schupfCandidates: config.schupfCandidates,
    schupfNet: schupfNet,
    schupfTemperature: config.schupfTemperature,
    callSearcher: config.pimcWorlds == 0
        ? null
        : switch (await _loadNet(config.beliefNetPath)) {
            final net? => EndgameSearcher(
              rolloutAgent: agentFactory,
              belief: BeliefModel(net.network),
            ),
            null => null,
          },
    callLabelAi: switch (config.callLabelAi) {
      null => null,
      final spec => switch (load(spec)) {
        final BotAi ai => ai,
        _ => throw FormatException('--call-label-ai=$spec is not our bot'),
      },
    },
    recordGames: config.recordGames,
    schupfExtended: config.schupfExtended || config.schupfLabelExtended,
    pimcWorlds: config.pimcWorlds,
    searches: ais != null
        ? const {}
        : await _sharedSearch(config, plainFactory, transformerEncoder),
    aiPlayer: ais == null
        ? null
        : (playerId, seat) => aiAt(seat).player(playerId),
    seatAis: ais == null ? null : [for (var s = 0; s < 4; s++) aiAt(s).name],
    onRoundEnd: playRows?.endRound,
    observers: [...?ais?.whereType<TableObserver>().toSet()],
  );

  try {
    await simulator.run();
  } finally {
    // The rows first: closing a bridge that died can throw.
    if (playRowsSink != null) {
      await playRowsSink.flush();
      await playRowsSink.close();
      stderr.writeln('play rows: ${playRows!.rows} decisions');
    }
    if (outputSink != null) {
      await outputSink.flush();
      await outputSink.close();
    }
    for (final observer in simulator.observers) {
      await observer.close();
    }
  }
}

// ── Config & CLI ──────────────────────────────────────────────────────────

// ── Players & Agent Factory ───────────────────────────────────────────────

String _cardToken(Card card) {
  if (card.face == CardFace.phoenix) {
    return 'phoenix:${card.value.toStringAsFixed(1)}';
  }
  return '${card.face.name}-${card.color.name}';
}

/// One endgame searcher for every seat (the bots' `--endgame-search`
/// settings decide where it applies); none without a search.
Future<Map<int, DecisionSearch>> _sharedSearch(
  _HeadlessConfig config,
  PlayerAgent Function(String, int) plainFactory,
  TokenEncoderFactory? transformerEncoder,
) async {
  if (config.endgameSearch == null && config.opponentEndgameSearch == null) {
    return const {};
  }
  final searcher = EndgameSearcher(
    rolloutAgent: plainFactory,
    belief: switch (await _loadNet(config.beliefNetPath)) {
      final LoadedNet net => BeliefModel(net.network),
      null => null,
    },
    value: switch (config.valueNetPath) {
      final String path when path.isNotEmpty => loadLeafEvaluator(
        await File(path).readAsBytes(),
        encoder: transformerEncoder,
      ),
      _ => null,
    },
  );
  return {for (var seat = 0; seat < 4; seat++) seat: searcher};
}

Future<LoadedNet?> _loadNet(String? path) async {
  if (path == null || path.isEmpty) return null;
  final file = File(path);
  if (!file.existsSync()) {
    throw StateError('Network file does not exist: $path');
  }
  return LoadedNet.fromBytes(await file.readAsBytes());
}
