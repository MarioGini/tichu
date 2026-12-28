import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/agent_decisions.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/record/recording_game_engine.dart';

import '../../utils/test_bots.dart';

void main() {
  test('the endgame search does not leak its playouts into the game '
      'record', () async {
    final engine = RecordingGameEngine(random: Random(3));
    final players = [
      for (var seat = 0; seat < 4; seat++)
        GamePlayer(
          id: 'bot_$seat',
          name: 'Bot $seat',
          seat: seat,
          type: PlayerType.automated,
        ),
    ];
    final state = engine.createGame(
      gameId: 'g',
      players: players,
      targetScore: 100000,
    );
    final record = engine.recordFor('g')!;
    final agents = [for (final p in players) testBots.build(p.seat)];
    final searcher = EndgameSearcher(rolloutAgent: testBots.build);

    // Play the real game; at every on-turn endgame decision, run the search
    // (as the app's AiTurnRunner does) and check the record is untouched.
    for (var steps = 0; searcher.rollouts < 50 && steps < 20000; steps++) {
      if (state.score.roundComplete) {
        engine.startNewRound(state);
        continue;
      }
      final request = AgentDecisions.next(state)!;
      final agent = agents[request.seat];
      final snap = GameSnapshot.of(state);
      var action = await AgentDecisions.resolve(request, agent, snap);
      if (action == null) continue;
      if (request.decision == Decision.turn) {
        final actions = record.actionCount;
        final log = record.roundLogs.last.encode();
        action = await searcher.refine(
          state: state,
          agent: testBots
              .withEndgameSearch(const EndgameSearch(halvingBudget: 8))
              .build(request.seat),
          chosen: action,
        );
        expect(record.actionCount, actions);
        expect(record.roundLogs.last.encode(), log);
      }
      engine.applyAction(state, action);
    }
    expect(searcher.rollouts, greaterThanOrEqualTo(50));
  });
}
