import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/bot_schupf.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/agents/nn/schupf_net.dart';
import 'package:tichu/agents/nn/tichu_call_actor.dart';
import 'package:tichu/agents/nn/wasm_mlp_kernel.dart';
import 'package:tichu/agents/nn/wasm_transformer_kernel.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/services/local/ai_turn_runner.dart';
import 'package:tichu/services/local/local_match_runtime.dart';
import 'package:tichu/services/local/search_workers.dart';

/// The bots the app plays with ([ShippedBots]). [load] starts at startup,
/// in the background (the home screen does not wait for it), and
/// everything that plays with the bots awaits it first: there are no bots
/// before it is done.
abstract final class AppBots {
  /// The loaded bots (set by [load]; tests set their own).
  static late BotConfig current;

  /// How the bots pass at the schupf: the player's option
  /// (`GameOptions.botSchupf`), read when a match builds its bots.
  static BotSchupf schupf = BotSchupf.learned;

  /// [current] passing by [schupf]: the bots a match plays with.
  static BotConfig get bots => current.withSchupf(schupf);

  /// The searcher's card-location model for [schupf], which it reads the
  /// passes by; null until [load] (uniform worlds).
  static BeliefModel? get belief =>
      schupf == BotSchupf.learned ? _learnedBelief : _ruleBelief;
  static BeliefModel? _learnedBelief;
  static BeliefModel? _ruleBelief;

  /// Values the search's truncated rollouts ([ShippedBots.valueAsset]);
  /// null until [load] or without the search.
  static LeafEvaluator? value;

  /// Workers that roll out the search's worlds with [current]'s bots
  /// (isolates natively, web workers in the browser); null = inline.
  /// They start after [load], in the background: null until they are
  /// ready, and searches run inline until then (matches look them up at
  /// every search).
  static RolloutWorkers? searchWorkers;

  /// Short description of the current bots, stored in game records.
  static String describe() =>
      'play: ${ShippedBots.playPolicyAsset}; '
      'schupf: ${switch (schupf) {
        BotSchupf.learned => ShippedBots.schupfNetAsset,
        BotSchupf.bestToPartner => 'best to partner',
        BotSchupf.twoHighCardsOdd => 'rule 2+HC Odd',
      }}; '
      '${current.endgameSearch != null ? 'endgame search; ' : ''}'
      '${value != null ? 'value: ${ShippedBots.valueAsset}; ' : ''}'
      'calls: ${ShippedBots.tichuActorAsset}, '
      '${ShippedBots.grandActorAsset}; dragon: rules';

  /// A match runtime on [engine] whose bots are these: [bots], with
  /// their search ([belief], [value], [searchWorkers]), or those of
  /// [agentFactory] (the workers hold [current]'s bots: not for those;
  /// the rollouts start after the schupf, so [schupf] does not matter
  /// there).
  static LocalMatchRuntime matchRuntime({
    required GameEngine engine,
    AgentFactory? agentFactory,
  }) => LocalMatchRuntime(
    engine: engine,
    agentFactory: agentFactory ?? bots.build,
    belief: belief,
    value: value,
    searchWorkers: agentFactory == null ? () => searchWorkers : null,
  );

  static Future<void>? _loading;

  /// Loads the bots, once: later calls return the same future, which
  /// completes when they are ready. When a net cannot be loaded (its
  /// download failed on the web) it fails with a [BotLoadException], and
  /// the next call tries again.
  static Future<void> load() => _loading ??= _loadOrForget();

  static Future<void> _loadOrForget() async {
    try {
      await _load();
    } on BotLoadException {
      _loading = null;
      rethrow;
    }
  }

  static Future<void> _load() async {
    const search = ShippedBots.useEndgameSearch;
    // All at once: one after the other, the round trips added up to
    // seconds on a phone.
    final (nets, valueData, transformerKernel, kernelBytes) = await (
      [
        for (final asset in const [
          ShippedBots.playPolicyAsset,
          ShippedBots.beliefAsset,
          ShippedBots.ruleBeliefAsset,
          ShippedBots.schupfNetAsset,
          ShippedBots.tichuActorAsset,
          ShippedBots.grandActorAsset,
        ])
          _loadAsset(asset),
      ].wait,
      search ? _loadAsset(ShippedBots.valueAsset) : Future<ByteData?>.value(),
      // The web: the value net's encoder on its wasm SIMD kernel.
      kIsWeb && search
          ? fetchWasmTransformerKernel()
          : Future<Uint8List?>.value(),
      // The web: the play net's wasm SIMD kernel (`kernels/`).
      kIsWeb ? fetchWasmKernel() : Future<Uint8List?>.value(),
    ).wait;
    final loaded = [for (final net in nets) ?net?.buffer.asUint8List()];
    if (loaded.length < nets.length || (search && valueData == null)) {
      throw const BotLoadException();
    }
    final [
      playNet,
      beliefNet,
      ruleBeliefNet,
      schupfNet,
      tichuActor,
      grandActor,
    ] = loaded;
    final valueBytes = valueData?.buffer.asUint8List();
    final encoder = transformerKernel == null
        ? null
        : await loadWasmTransformerEncoder(transformerKernel);
    value = valueBytes == null
        ? null
        : loadLeafEvaluator(valueBytes, encoder: encoder);
    final playScorer = kernelBytes == null
        ? null
        : await loadWasmScorer(kernelBytes);
    _learnedBelief = BeliefModel(LoadedNet.fromBytes(beliefNet).network);
    _ruleBelief = BeliefModel(LoadedNet.fromBytes(ruleBeliefNet).network);
    current = ShippedBots.config(
      play: LoadedNet.fromBytes(playNet),
      schupfNet: SchupfNet(LoadedNet.fromBytes(schupfNet).network),
      tichuActor: TichuCallActor.fromBytes(tichuActor),
      grandActor: TichuCallActor.fromBytes(grandActor),
      // Float32 SIMD (NEON on phones, SSE on desktop): ~3x faster, as
      // in the headless duels that evaluated these bots. On the web
      // Float32x4 is emulated and slower, so the web keeps float64.
      simdInference: !kIsWeb,
      // The web: float32 x4 in the wasm kernel (dart2js emulates
      // Float32x4); float64 in Dart where the browser lacks wasm SIMD.
      playScorer: playScorer,
    );
    // Not awaited: the app must not wait for the workers. A browser may
    // kill a web worker before it reports ready (phones, for memory),
    // which kept the loading screen up for good.
    if (search) {
      unawaited(
        startSearchWorkers(
          current,
          SearchWorkerAssets(
            playNet: playNet,
            tichuActor: tichuActor,
            kernel: playScorer == null ? null : kernelBytes,
            valueNet: valueBytes,
            transformerKernel: transformerKernel,
          ),
          value: value,
        ).then((workers) => searchWorkers = workers),
      );
    }
  }

  /// The asset [key], or null when it cannot be loaded: missing, or a
  /// download that failed on the web. As [PlatformAssetBundle.load], which
  /// reports that with a [FlutterError], an [Error] the app does not catch.
  static Future<ByteData?> _loadAsset(String key) async =>
      ServicesBinding.instance.defaultBinaryMessenger.send(
        'flutter/assets',
        ByteData.sublistView(utf8.encode(Uri(path: Uri.encodeFull(key)).path)),
      );
}

/// The bots' nets could not be loaded (a download that failed on the web).
class BotLoadException implements Exception {
  const BotLoadException();

  @override
  String toString() => 'The bots could not be loaded. Try again.';
}
