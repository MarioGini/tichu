import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/player_agent.dart';
import 'package:tichu/services/local/search_workers.dart';

/// One worker per core, at most 4 (8 worlds: two each). The UI isolate
/// only waits while they work. Measured on 4 cores: 4 workers 31 ms per
/// searched decision, 3 workers 35 ms, inline 64-71 ms.
int get searchWorkerCount => min(4, Platform.numberOfProcessors);

Future<RolloutWorkers?> startSearchWorkers(
  BotConfig config,
  SearchWorkerAssets assets, {
  LeafEvaluator? value,
}) async {
  final size = searchWorkerCount;
  return size < 2
      ? null
      : IsolateRolloutWorkers(_rolloutBots(config), size, value: value);
}

/// Top level, so the closure captures only [config] (sent to isolates).
PlayerAgent Function(String, int) _rolloutBots(BotConfig config) =>
    (id, _) => config.build(id);

/// [size] long-lived isolates, each holding its own copy of the rollout
/// bots and the [value] net (sent once, when the first search starts
/// them): a search sends them only its worlds and actions. Spawning an
/// isolate per search (`Isolate.run`) copied the nets every time and was
/// slower than one isolate.
class IsolateRolloutWorkers implements RolloutWorkers {
  IsolateRolloutWorkers(this._agentFor, this.size, {this.value});

  final PlayerAgent Function(String playerId, int seat) _agentFor;

  /// Values the truncated rollouts' leaves (`leafAfter`).
  final LeafEvaluator? value;

  @override
  final int size;

  Future<List<_Worker>>? _workers;

  Future<List<_Worker>> _start() => Future.wait([
    for (var i = 0; i < size; i++) _Worker.spawn(_agentFor, value),
  ]);

  @override
  Future<List<List<(double, double)?>>> rollOut(
    GameEngineState base,
    List<Deal> deals,
    Map<int, GameAction> actions,
    int count, {
    int? leafAfter,
  }) async {
    final workers = await (_workers ??= _start());
    var worker = workers.first;
    for (final w in workers) {
      if (w.busy < worker.busy) worker = w;
    }
    return worker.rollOut(base, deals, actions, count, leafAfter);
  }

  /// Stops the isolates (tests); the next search starts new ones.
  Future<void> close() async {
    final workers = _workers;
    _workers = null;
    if (workers == null) return;
    for (final w in await workers) {
      w.close();
    }
  }
}

typedef _Request = (
  SendPort reply,
  GameEngineState base,
  List<Deal> deals,
  Map<int, GameAction> actions,
  int count,
  int? leafAfter,
);

class _Worker {
  _Worker(this._isolate, this._requests, this._errors, this._errorPort);

  final Isolate _isolate;
  final SendPort _requests;

  /// Uncaught errors of the isolate (bugs): they fail the pending
  /// requests instead of leaving them waiting forever.
  final Stream<Object?> _errors;
  final ReceivePort _errorPort;

  /// Requests sent and not yet answered.
  int busy = 0;

  static Future<_Worker> spawn(
    PlayerAgent Function(String playerId, int seat) agentFor,
    LeafEvaluator? value,
  ) async {
    final ready = ReceivePort();
    final errorPort = ReceivePort();
    final isolate = await Isolate.spawn(
      _main,
      (ready.sendPort, agentFor, value),
      onError: errorPort.sendPort,
      debugName: 'search worker',
    );
    final requests = await ready.first as SendPort;
    return _Worker(isolate, requests, errorPort.asBroadcastStream(), errorPort);
  }

  Future<List<List<(double, double)?>>> rollOut(
    GameEngineState base,
    List<Deal> deals,
    Map<int, GameAction> actions,
    int count,
    int? leafAfter,
  ) async {
    busy++;
    final reply = ReceivePort();
    _requests.send((reply.sendPort, base, deals, actions, count, leafAfter));
    final failed = _errors.first.then<Object?>((error) {
      final [message, stack] = error! as List<Object?>;
      throw RemoteError('$message', '$stack');
    });
    final result = await Future.any([reply.first, failed]);
    reply.close();
    busy--;
    return result! as List<List<(double, double)?>>;
  }

  void close() {
    _errorPort.close();
    _isolate.kill(priority: Isolate.immediate);
  }

  static void _main(
    (SendPort, PlayerAgent Function(String playerId, int seat), LeafEvaluator?)
    init,
  ) {
    final (ready, agentFor, value) = init;
    final requests = ReceivePort();
    ready.send(requests.sendPort);
    requests.listen((message) async {
      final (reply, base, deals, actions, count, leafAfter) =
          message as _Request;
      reply.send(
        await EndgameSearcher.rollOutWorlds(
          base,
          deals,
          actions,
          count,
          agentFor,
          leafAfter: leafAfter,
          value: value,
        ),
      );
    });
  }
}
