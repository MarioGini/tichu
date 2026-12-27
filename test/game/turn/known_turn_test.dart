import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/bot_agent.dart';
import 'package:tichu/agents/bot_turn_rules.dart';
import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/turn_handler.dart';

import '../../utils/test_bots.dart';

const _players = [
  GamePlayer(id: 'p1', name: 'P1', seat: 0, type: PlayerType.automated),
  GamePlayer(id: 'p2', name: 'P2', seat: 1, type: PlayerType.automated),
  GamePlayer(id: 'p3', name: 'P3', seat: 2, type: PlayerType.automated),
  GamePlayer(id: 'p4', name: 'P4', seat: 3, type: PlayerType.automated),
];

void main() {
  // The engine takes a bot's turn as it is (`PlayTurnAction.turn`): it must
  // be the one it would read off the cards.
  test('a generated turn is the turn the engine reads off its cards', () async {
    final engine = GameEngineImpl(random: Random(3));
    final state = engine.createGame(
      gameId: 'known_turn',
      players: _players,
      targetScore: 100000,
    );
    engine.startGame(state);
    final agents = {for (final p in _players) p.id: testBots.build(p.id)};
    final handler = TurnHandler();
    final kinds = <String, int>{};
    final wrong = <String, int>{};
    for (var n = 0; n < 4000; n++) {
      final request = AgentDecisions.next(engine, state);
      if (request == null || state.scoreTracker.state.roundComplete) {
        engine.startNewRound(state);
        continue;
      }
      final snapshot = engine.buildSnapshot(state);
      if (request is TurnRequest) {
        for (final turn in botTurnOptions(snapshot, request.playerId).turns) {
          if (BotAgent.engineTurn(turn) == null) continue;
          // The engine sorts this list and logs it.
          final cards = [...turn.cards];
          final read = handler
              .handleTurn(state.deck, cards, state.deck.wish)
              .turn;
          final kind = turn.type.name;
          kinds[kind] = (kinds[kind] ?? 0) + 1;
          String show(List<Card> cards) => [
            for (final c in cards)
              '${c.color.index}.${c.face.index}.${c.value}',
          ].join(' ');
          if (read.type != turn.type ||
              read.value != turn.value ||
              show(cards) != show(BotAgent.loggedCards(turn)) ||
              show(read.cards) != show(turn.cards)) {
            wrong[kind] = (wrong[kind] ?? 0) + 1;
            if (wrong[kind]! < 3) {
              printOnFailure(
                '$kind ${turn.value}: ${show(turn.cards)}\n'
                '   read ${read.type.name} ${read.value}: ${show(read.cards)}',
              );
            }
          }
        }
      }
      final action = await AgentDecisions.resolve(
        request,
        agents[request.playerId]!,
        snapshot,
        state,
      );
      if (action != null) engine.applyAction(state, action);
    }
    expect(kinds.length, greaterThan(5), reason: '$kinds');
    expect(wrong, isEmpty, reason: 'of $kinds');
  });
}
