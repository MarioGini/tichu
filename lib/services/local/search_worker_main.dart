// Entry point of the web's search worker (`web/search_worker.js`, built by
// `tool/build_web.sh`): rolls out endgame-search worlds for the page
// (`search_workers_web.dart`). Messages: an init array [init, play net
// bytes, wasm kernel bytes or null, value net bytes or null, transformer
// kernel bytes or null, Tichu call actor bytes], answered with 'ready'; then JSON requests
// {id, base, deals, actions, count, leafAfter}, answered with {id, points}.
import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/agents/nn/tichu_call_actor.dart';
import 'package:tichu/agents/nn/wasm_mlp_kernel.dart';
import 'package:tichu/agents/nn/wasm_transformer_kernel.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/game/engine_state_codec.dart';

@JS('self')
external _Scope get _self;

extension type _Scope(JSObject _) implements JSObject {
  external JSFunction? get onmessage;
  external set onmessage(JSFunction? handler);
  external void postMessage(JSAny? message);
}

extension type _MessageEvent(JSObject _) implements JSObject {
  external JSAny? get data;
}

void main() {
  final bots = Completer<_Bots>();
  // Requests run one at a time, in order.
  var queue = Future<void>.value();
  void onMessage(_MessageEvent event) {
    final data = event.data;
    if (data.isA<JSArray>()) {
      final init = (data! as JSArray).toDart;
      unawaited(
        _load(
          init[1]! as JSUint8Array,
          init[2] as JSUint8Array?,
          init[3] as JSUint8Array?,
          init[4] as JSUint8Array?,
          init[5]! as JSUint8Array,
        ).then((loaded) {
          bots.complete(loaded);
          _self.postMessage('ready'.toJS);
        }),
      );
      return;
    }
    final request =
        jsonDecode((data! as JSString).toDart) as Map<String, Object?>;
    queue = queue.then((_) async {
      final (config, value) = await bots.future;
      final points = await EndgameSearcher.rollOutWorlds(
        decodeEngineState(request['base']! as Map<String, Object?>),
        [for (final d in request['deals']! as List) decodeDeal(d)],
        {
          for (final a in request['actions']! as List)
            (a as List)[0]! as int: decodeSearchAction(a[1]),
        },
        request['count']! as int,
        (id, _) => config.build(id),
        leafAfter: request['leafAfter'] as int?,
        value: value,
      );
      _self.postMessage(
        jsonEncode({
          'id': request['id'],
          'points': [
            for (final row in points)
              [for (final p in row) encodeRoundPoints(p)],
          ],
        }).toJS,
      );
    });
  }

  _self.onmessage = onMessage.toJS;
}

/// The rollout bots and the leaves' value net.
typedef _Bots = (BotConfig, LeafEvaluator?);

/// The page's rollout bots: its play net, scored by the wasm kernel when
/// the page uses it (the same config as `AppBots.current` for play), and
/// its value net, encoded by the transformer kernel when the page has it.
Future<_Bots> _load(
  JSUint8Array playNet,
  JSUint8Array? kernel,
  JSUint8Array? valueNet,
  JSUint8Array? transformerKernel,
  JSUint8Array tichuActor,
) async {
  final kernelBytes = kernel?.toDart;
  final scorer = kernelBytes == null ? null : await loadWasmScorer(kernelBytes);
  final encoderBytes = transformerKernel?.toDart;
  final encoder = encoderBytes == null
      ? null
      : await loadWasmTransformerEncoder(encoderBytes);
  return (
    // The rollouts play without a search of their own.
    ShippedBots.config(
      play: LoadedNet.fromBytes(playNet.toDart),
      tichuActor: TichuCallActor.fromBytes(tichuActor.toDart),
      search: null,
      playScorer: scorer,
    ),
    valueNet == null
        ? null
        : loadLeafEvaluator(valueNet.toDart, encoder: encoder),
  );
}
