import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/agents/tichu_ai.dart';
import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';

const _players = [
  GamePlayer(id: 'p0', name: 'p0', seat: 0, type: PlayerType.automated),
  GamePlayer(id: 'p1', name: 'p1', seat: 1, type: PlayerType.automated),
  GamePlayer(id: 'p2', name: 'p2', seat: 2, type: PlayerType.automated),
  GamePlayer(id: 'p3', name: 'p3', seat: 3, type: PlayerType.automated),
];

void main() {
  test('an AI player makes every decision of a round', () async {
    final engine = GameEngineImpl(random: Random(11));
    final state = engine.createGame(
      gameId: 'tichu_ai_test',
      players: _players,
      targetScore: 100000,
    );
    engine.startGame(state);
    final ai = BotAi(
      'play net, small search',
      BotConfig(
        play: LoadedNet.fromBytes(
          File(ShippedBots.playPolicyAsset).readAsBytesSync(),
        ),
        // The search needs the play net's moves to improve on.
        endgameSearch: const EndgameSearch(maxCards: 6, halvingBudget: 8),
      ),
    );
    final seats = {for (final p in _players) p.id: ai.player(p.id)};
    final preSchupf = <String>{};
    final kinds = <Type>{};
    for (var rounds = 0; rounds < 3; rounds++) {
      preSchupf.clear();
      for (var steps = 0; !state.scoreTracker.state.roundComplete; steps++) {
        expect(steps, lessThan(5000));
        final request = AgentDecisions.next(
          engine,
          state,
          preSchupfDecided: preSchupf,
        )!;
        kinds.add(request.runtimeType);
        if (request is PreSchupfTichuRequest) preSchupf.add(request.playerId);
        final action = await seats[request.playerId]!.decide(
          request,
          engine.buildSnapshot(state),
          state,
        );
        if (action != null) engine.applyAction(state, action);
      }
      engine.startNewRound(state);
    }
    expect(
      kinds,
      containsAll([
        GrandTichuRequest,
        PreSchupfTichuRequest,
        SchupfRequest,
        SchupfReceiptRequest,
        TurnRequest,
      ]),
    );
    expect(ai.search!.searches, greaterThan(0));
  });
}
