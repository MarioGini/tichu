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
import 'package:tichu/agents/player_agent.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/services/local/ai_turn_runner.dart';
import 'package:tichu/services/local/local_match_runtime.dart';
import 'package:tichu/services/local/search_workers.dart';

/// The bots the app plays with ([ShippedBots]). [load] starts once
/// the home screen shows, in the background, and
/// everything that plays with the bots awaits it first: there are no bots
/// before it is done.
abstract final class AppBots {
  /// The loaded bots (set by [load]; tests set their own).
  static late BotConfig current;

  /// How the bots pass at the schupf: the player's option
  /// (`GameOptions.botSchupf`), read when a round builds its bots.
  static BotSchupf schupf = BotSchupf.learned;

  /// [current] passing by [schupf]: the bots a round plays with.
  static BotConfig get bots => current.withSchupf(schupf);

  /// The searcher's card-location model; null until [loadSearch].
  static BeliefModel? belief;

  /// Values the search's truncated rollouts ([ShippedBots.valueAsset]);
  /// null until [loadSearch] or without the search.
  static LeafEvaluator? value;

  /// Workers that roll out the search's worlds with [current]'s bots
  /// (isolates natively, web workers in the browser); null = inline.
  /// They start after [loadSearch], in the background: null until they are
  /// ready, and searches run inline until then (matches look them up at
  /// every search).
  static RolloutWorkers? searchWorkers;

  /// What the bots search with, or null until [loadSearch]: they play
  /// without the search meanwhile, in games already running too.
  static SearchResources? search() => value == null
      ? null
      : (belief: belief, value: value, workers: searchWorkers);

  /// Short description of the current bots, stored in game records.
  static String describe() =>
      'play: ${ShippedBots.playPolicyAsset}; '
      'schupf: ${switch (schupf) {
        BotSchupf.learned => ShippedBots.schupfNetAsset,
        BotSchupf.bestToPartner => 'best to partner',
        BotSchupf.twoHighCardsOdd => 'rule 2+HC Odd',
      }}; '
      '${current.endgameSearch == null
          ? ''
          : value == null
          ? 'endgame search once loaded; '
          : 'endgame search; value: ${ShippedBots.valueAsset}; '}'
      'calls: ${ShippedBots.tichuActorAsset}, '
      '${ShippedBots.grandActorAsset}; dragon: rules';

  /// A match runtime on [engine] whose bots are these: [bots], with
  /// their [search], or those of
  /// [agentFactory] (the workers hold [current]'s bots: not for those;
  /// the rollouts start after the schupf, so [schupf] does not matter
  /// there).
  static LocalMatchRuntime matchRuntime({
    required GameEngine engine,
    AgentFactory? agentFactory,
  }) => LocalMatchRuntime(
    engine: engine,
    // Looks [bots] up at every build: [schupf] may change between rounds.
    agentFactory: agentFactory ?? (seat) => bots.build(seat),
    search: agentFactory == null
        ? search
        : () => switch (search()) {
            null => null,
            final own => (belief: own.belief, value: own.value, workers: null),
          },
  );

  static Future<void>? _loading;

  /// Loads the bots, once: later calls return the same future, which
  /// completes when they are ready to play. The nets of their search, two
  /// thirds of the download, follow in the background ([loadSearch]). When a
  /// net cannot be loaded (its download failed on the web) it fails with a
  /// [BotLoadException], and the next call tries again.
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
    // All at once: one after the other, the round trips added up to
    // seconds on a phone.
    final (nets, kernel) = await (
      _loadAssets(const [
        ShippedBots.playPolicyAsset,
        ShippedBots.schupfNetAsset,
        ShippedBots.tichuActorAsset,
        ShippedBots.grandActorAsset,
      ]),
      // The web: the play net's wasm SIMD kernel (`kernels/`).
      kIsWeb ? fetchWasmKernel() : Future<Uint8List?>.value(),
    ).wait;
    if (nets == null) throw const BotLoadException();
    final [playNet, schupfNet, tichuActor, grandActor] = nets;
    final playScorer = kernel == null ? null : await loadWasmScorer(kernel);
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
    if (ShippedBots.useEndgameSearch) {
      _searchLoading = _loadSearch(
        current,
        playNet: playNet,
        tichuActor: tichuActor,
        kernel: kernel,
      );
    }
  }

  static Future<void>? _searchLoading;

  /// Completes when the bots play with their search: [load], then its nets.
  static Future<void> loadSearch() async {
    await load();
    await _searchLoading;
  }

  /// The wait before the search's nets are asked for again after a failed
  /// download.
  static const _retryDelay = Duration(seconds: 10);

  /// Loads the nets of the search of [bots], then starts its workers with
  /// the nets and the kernel they share with it. A failed download is
  /// repeated until it succeeds: the bots play on without the search.
  static Future<void> _loadSearch(
    BotConfig bots, {
    required Uint8List playNet,
    required Uint8List tichuActor,
    required Uint8List? kernel,
  }) async {
    // The web: the value and belief nets' encoder on its wasm SIMD kernel.
    final transformerKernel = kIsWeb
        ? await fetchWasmTransformerKernel()
        : null;
    const assets = [ShippedBots.beliefAsset, ShippedBots.valueAsset];
    var nets = await _loadAssets(assets);
    while (nets == null) {
      await Future<void>.delayed(_retryDelay);
      nets = await _loadAssets(assets);
    }
    final [beliefNet, valueNet] = nets;
    final encoder = transformerKernel == null
        ? null
        : await loadWasmTransformerEncoder(transformerKernel);
    belief = BeliefModel.fromSafetensorsBytes(beliefNet, encoder: encoder);
    value = loadLeafEvaluator(valueNet, encoder: encoder);
    // Not awaited: searches run without the workers until they are ready. A
    // browser may kill a web worker before it reports that (phones, for
    // memory).
    unawaited(
      startSearchWorkers(
        bots,
        SearchWorkerAssets(
          playNet: playNet,
          tichuActor: tichuActor,
          kernel: kernel,
          valueNet: valueNet,
          transformerKernel: transformerKernel,
        ),
        value: value,
      ).then((workers) => searchWorkers = workers),
    );
  }

  /// The assets [keys], or null when one cannot be loaded.
  static Future<List<Uint8List>?> _loadAssets(List<String> keys) async {
    final loaded = await [for (final key in keys) _loadAsset(key)].wait;
    final present = [for (final data in loaded) ?data?.buffer.asUint8List()];
    return present.length == keys.length ? present : null;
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
