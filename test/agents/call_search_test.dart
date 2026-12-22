import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/bot_agent.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/tichu_call_strategy.dart';
import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/simulation.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';

import '../utils/test_bots.dart';

/// The search of the Tichu call ([EndgameSearch.callWorlds]): the playouts
/// are faked by workers that pay `callPoints` with the call and nothing
/// without it.
class _FakeWorkers implements RolloutWorkers {
  _FakeWorkers(this.callPoints);

  final double callPoints;
  final List<Map<int, GameAction>> asked = [];

  @override
  int get size => 2;

  @override
  Future<List<List<(double, double)?>>> rollOut(
    GameEngineState base,
    List<Deal> deals,
    Map<int, GameAction> actions,
    int count, {
    int? leafAfter,
  }) async {
    asked.add(actions);
    final team = base.players[base.currentPlayerIndex].seat % 2;
    (double, double) lead(double points) =>
        team == 0 ? (points, 0) : (0, points);
    return [
      for (final _ in deals) [lead(callPoints), lead(0)],
    ];
  }
}

const _players = [
  GamePlayer(id: 'p1', name: 'P1', seat: 0, type: PlayerType.automated),
  GamePlayer(id: 'p2', name: 'P2', seat: 1, type: PlayerType.automated),
  GamePlayer(id: 'p3', name: 'P3', seat: 2, type: PlayerType.automated),
  GamePlayer(id: 'p4', name: 'P4', seat: 3, type: PlayerType.automated),
];

/// Never calls by itself: every call is the search's.
const _never = DefaultTichuCallStrategy(
  tichuThreshold: 1000,
  grandTichuThreshold: 1000,
);

/// The first lead of a round and the bot to make it.
Future<(GameEngineState, BotAgent)> _firstLead(double bias) async {
  final engine = GameEngineImpl(random: Random(3));
  final state = engine.createGame(gameId: 'call_search', players: _players);
  engine.startGame(state);
  while (true) {
    final request = AgentDecisions.next(engine, state)!;
    final agent = BotAgent(
      request.playerId,
      playPolicy: testBots.build(request.playerId).playPolicy,
      tichuCallStrategy: _never,
      endgameSearch: EndgameSearch(
        halvingBudget: 4,
        maxCards: 0,
        callWorlds: 8,
        callBias: bias,
      ),
    );
    if (request is TurnRequest) return (state, agent);
    final action = await AgentDecisions.resolve(
      request,
      agent,
      engine.buildSnapshot(state),
      state,
    );
    if (action != null) engine.applyAction(state, action);
  }
}

Future<(GameAction, GameAction, _FakeWorkers)> _refine({
  required double callPoints,
  double bias = 0,
  void Function(GameEngineState state, String playerId)? before,
}) async {
  final (state, agent) = await _firstLead(bias);
  before?.call(state, agent.playerId);
  final workers = _FakeWorkers(callPoints);
  final chosen = await agent.selectTurn(simulationEngine.buildSnapshot(state));
  final refined = await EndgameSearcher(
    rolloutAgent: (id, _) => testBots.build(id),
    workers: workers,
  ).refine(state: state, agent: agent, chosen: chosen);
  return (chosen, refined, workers);
}

void main() {
  test('calls when the playouts with the call score more', () async {
    final (chosen, refined, workers) = await _refine(callPoints: 90);
    expect(refined, isA<CallTichuAction>());
    // The other branch makes the bot's play without a call.
    expect(workers.asked.first[1], same(chosen));
  });

  test('plays on when the advantage does not make up for the bias', () async {
    final (chosen, refined, _) = await _refine(callPoints: 90, bias: -100);
    expect(refined, same(chosen));
  });

  test('never after the partner called', () async {
    final (chosen, refined, workers) = await _refine(
      callPoints: 90,
      before: (state, playerId) {
        final me = state.players.firstWhere((p) => p.id == playerId).seat;
        final partner = state.players.firstWhere((p) => p.seat == (me + 2) % 4);
        simulationEngine.applyAction(
          state,
          CallTichuAction(playerId: partner.id),
        );
      },
    );
    expect(refined, same(chosen));
    expect(workers.asked, isEmpty);
  });
}
