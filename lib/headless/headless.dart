import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:tichu/agents/agent_decisions.dart';
import 'package:tichu/agents/bot_agent.dart';
import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/nn_schupf_strategy.dart';
import 'package:tichu/agents/nn/policy_sampling.dart';
import 'package:tichu/agents/nn/schupf_net.dart';
import 'package:tichu/agents/nn/tichu_call_actor.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/agents/simulation.dart';
import 'package:tichu/agents/tichu_ai.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/scoring/score_data.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/rules.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/headless/ai_specs.dart';
import 'package:tichu/headless/external_ai.dart';
import 'package:tichu/headless/native_mlp_kernel.dart';
import 'package:tichu/headless/native_transformer_kernel.dart';
import 'package:tichu/headless/native_trunk_kernel.dart';
import 'package:tichu/headless/play_options.dart';
import 'package:tichu/headless/recorded_games.dart';

part 'bc_transition_writer.dart';
part 'headless_args.dart';
part 'headless_decisions.dart';
part 'headless_game_records.dart';
part 'headless_labels.dart';
part 'headless_simulator.dart';

Future<void> main(List<String> args) async {
  final config = _Config(args);
  if (config.showHelp) {
    stdout.writeln(_usage);
    return;
  }

  final outputSink = config.outputFormat == _OutputFormat.none
      ? null
      : File(config.outputPath).openWrite();

  final random = config.seed == null ? Random() : Random(config.seed);

  // The policy team uses every learned component given on the command line
  // (the shipped play net without --nn-policy); the opponent team plays
  // --opponent-policy (or the policy team's play net) with the call rules
  // and the hand-written schupf, unless its own nets are given.
  final nativeKernelPath = config.nativeKernelPath;
  final kernel = nativeKernelPath == null
      ? null
      : NativeMlpKernel.open(nativeKernelPath);
  final playScorer = kernel?.scorer;
  final playTrunk = nativeKernelPath == null
      ? null
      : NativeTrunkKernel.open(nativeKernelPath).runner;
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
  final (schupf, schupfNet) = await _loadSchupf(
    config.schupfNetPath,
    sampling: config.sampleSchupf
        ? PolicySampling(temperature: 1, random: random)
        : null,
  );
  final policyPlay = await _readNet(
    config.nnPolicyPath ?? ShippedBots.playPolicyAsset,
  );
  final policyConfig = BotConfig(
    play: policyPlay,
    schupf: schupf,
    schupfNet: schupfNet,
    simdInference: config.simd,
    playScorer: playScorer,
    playTrunk: playTrunk,
    schupfScorer: schupfScorer,
    schupfExtended: config.schupfExtended,
    ruleSchupf: config.schupfRule,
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
  final (opponentSchupf, opponentSchupfNet) = await _loadSchupf(
    config.opponentSchupfNetPath,
  );
  final opponentConfig = BotConfig(
    play: opponentPolicy ?? policyPlay,
    schupf: opponentSchupf,
    schupfNet: opponentSchupfNet,
    simdInference: config.simd,
    playScorer: playScorer,
    playTrunk: playTrunk,
    schupfScorer: schupfScorer,
    schupfExtended: config.opponentSchupfExtended,
    ruleSchupf: config.opponentSchupfRule,
  );

  final aiSpec = config.ai;
  TichuAi load(String spec) => loadAi(
    spec,
    playScorer: playScorer,
    playTrunk: playTrunk,
    simd: config.simd,
    transformerEncoder: transformerEncoder,
  );
  // Each team's AI, the policy team's (--ai, or the policy flags) first.
  final policyAi = aiSpec == null
      ? BotAi('policy', policyConfig)
      : load(aiSpec);
  final opponentAi = switch (config.opponentAi ?? aiSpec) {
    final String spec => load(spec),
    // --mixed and the opponent flags: the frozen opponent nets.
    null when config.hasOpponent || config.opponentSchupfRule => BotAi(
      'opponent',
      opponentConfig,
    ),
    null => policyAi,
  };
  bool isPolicySeat(int seat) => seat.isEven != config.swapTeams;
  final simulator = _HeadlessSimulator(
    config,
    random: random,
    output: outputSink,
    ais: [
      for (var seat = 0; seat < 4; seat++)
        if (isPolicySeat(seat)) policyAi else opponentAi,
    ],
    // Which seats get rollout labels: the policy team when it plays a
    // different opponent (--mixed / --opponent-policy), else all.
    isLearnerSeat: config.hasOpponent ? isPolicySeat : (_) => true,
  );

  try {
    await simulator.run();
  } finally {
    if (outputSink != null) {
      await outputSink.flush();
      await outputSink.close();
    }
    for (final observer in simulator.observers) {
      await observer.close();
    }
  }
}

/// The net of a schupf flag: a scorer of candidate passes, or the
/// [SchupfNet].
Future<(LoadedNet?, SchupfNet?)> _loadSchupf(
  String? path, {
  PolicySampling? sampling,
}) async {
  final net = await _loadNet(path);
  return net != null && SchupfNet.fits(net.network)
      ? (null, SchupfNet(net.network, sampling: sampling))
      : (net, null);
}

Future<LoadedNet?> _loadNet(String? path) async =>
    path == null || path.isEmpty ? null : _readNet(path);

Future<LoadedNet> _readNet(String path) async {
  final file = File(path);
  if (!file.existsSync()) {
    throw StateError('Network file does not exist: $path');
  }
  return LoadedNet.fromBytes(await file.readAsBytes());
}
