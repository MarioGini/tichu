import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/round_log.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';

import '../utils/test_bots.dart';

const _players = [
  GamePlayer(id: 'p1', name: 'P1', seat: 0, type: PlayerType.automated),
  GamePlayer(id: 'p2', name: 'P2', seat: 1, type: PlayerType.automated),
  GamePlayer(id: 'p3', name: 'P3', seat: 2, type: PlayerType.automated),
  GamePlayer(id: 'p4', name: 'P4', seat: 3, type: PlayerType.automated),
];

RoundLogEntry _clone(RoundLogEntry e) => RoundLogEntry(
  playerId: e.playerId,
  cards: e.cards,
  trickType: e.trickType,
  trickValue: e.trickValue,
  trickWinner: e.trickWinner,
  wish: e.wish,
);

void main() {
  test(
    'features that continue a kept log equal those from its start',
    () async {
      final engine = GameEngineImpl(random: Random(8));
      final state = engine.createGame(
        gameId: 'history_start',
        players: _players,
        targetScore: 100000,
      );
      engine.startGame(state);
      final agents = {for (final p in _players) p.id: testBots.build(p.id)};
      var long = 0;
      for (var n = 0; n < 1200; n++) {
        final request = AgentDecisions.next(engine, state);
        if (request == null || state.scoreTracker.state.roundComplete) {
          engine.startNewRound(state);
          continue;
        }
        if (request is TurnRequest) {
          final id = request.playerId;
          List<double> features() => encodeStateFeatures(
            snapshot: engine.buildSnapshot(state),
            playerId: id,
          );
          // The first call keeps a start if none fits, the next continues it.
          final first = features();
          final continued = features();
          // Entries nobody has seen: from the beginning.
          final log = [...state.roundLog];
          state.roundLog.setAll(0, log.map(_clone));
          final fresh = encodeStateFeatures(
            snapshot: engine.buildSnapshot(state.copy()),
            playerId: id,
          );
          state.roundLog.setAll(0, log);
          expect(first, fresh, reason: 'step $n');
          expect(continued, fresh, reason: 'step $n');
          if (log.length > 30) long++;
        }
        final action = await AgentDecisions.resolve(
          request,
          agents[request.playerId]!,
          engine.buildSnapshot(state),
          state,
        );
        if (action != null) engine.applyAction(state, action);
      }
      expect(long, greaterThan(100));
    },
  );
}
