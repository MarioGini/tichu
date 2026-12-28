import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/agent_decisions.dart';
import 'package:tichu/agents/bot_agent.dart';
import 'package:tichu/agents/simulation.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/services/local/engine_state_json.dart';
import 'package:tichu/services/transport/game_json.dart';

import '../../utils/test_bots.dart';

const _players = [
  GamePlayer(id: 'p1', name: 'P1', seat: 0, type: PlayerType.automated),
  GamePlayer(id: 'p2', name: 'P2', seat: 1, type: PlayerType.automated),
  GamePlayer(id: 'p3', name: 'P3', seat: 2, type: PlayerType.automated),
  GamePlayer(id: 'p4', name: 'P4', seat: 3, type: PlayerType.automated),
];

GameEngineState _roundTrip(GameEngineState s) =>
    engineStateFromJson(jsonDecode(jsonEncode(engineStateToJson(s))) as Json);

void main() {
  test(
    'every state of whole rounds survives JSON and plays out the same',
    () async {
      final engine = GameEngine(random: Random(11));
      final state = engine.createGame(gameId: 'codec', players: _players);
      final agents = [for (final p in _players) testBots.build(p.seat)];
      var checked = 0;
      var playedOut = 0;
      for (var steps = 0; steps < 3000; steps++) {
        if (state.score.gameComplete) break;
        if (state.score.roundComplete) {
          engine.startNewRound(state);
          continue;
        }
        final json = jsonEncode(engineStateToJson(state));
        final copy = _roundTrip(state);
        expect(jsonEncode(engineStateToJson(copy)), json);
        checked++;
        if (steps % 25 == 0) {
          // Fresh bots are deterministic: same state, same result.
          List<BotAgent> bots() => [
            for (final p in _players) testBots.build(p.seat),
          ];
          final a = await playOutRound(state.copy(), bots());
          final b = await playOutRound(copy, bots());
          expect(b, a);
          playedOut++;
        }
        final request = AgentDecisions.next(state)!;
        final action = await AgentDecisions.resolve(
          request,
          agents[request.seat],
          GameSnapshot.of(state),
        );
        if (action != null) engine.applyAction(state, action);
      }
      expect(checked, greaterThan(500));
      expect(playedOut, greaterThan(20));
    },
  );

  test('search actions survive JSON', () {
    final card = _roundTrip(
      GameEngine(random: Random(3)).createGame(gameId: 'a', players: _players),
    ).hands[0];
    for (final action in <GameAction>[
      const PassAction(playerId: 'p2'),
      PlayTurnAction(playerId: 'p1', cards: card.take(2).toList()),
    ]) {
      final back = actionFromJson(
        jsonDecode(jsonEncode(actionToJson(action))) as Json,
      );
      expect(jsonEncode(actionToJson(back)), jsonEncode(actionToJson(action)));
    }
  });
}
