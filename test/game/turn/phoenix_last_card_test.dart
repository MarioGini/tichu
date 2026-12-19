import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/smart_ai_agent.dart';
import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/engine_state.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';
import 'package:tichu/game/turn/tichu_data.dart';

const _players = [
  GamePlayer(id: 'p1', name: 'P1', seat: 0, type: PlayerType.automated),
  GamePlayer(id: 'p2', name: 'P2', seat: 1, type: PlayerType.automated),
  GamePlayer(id: 'p3', name: 'P3', seat: 2, type: PlayerType.automated),
  GamePlayer(id: 'p4', name: 'P4', seat: 3, type: PlayerType.automated),
];

final _phoenix = Card(CardFace.phoenix, CardColor.special);

/// A player who goes out with a single Phoenix (two or more others still
/// holding cards): the others may still beat it or pass; when all pass the
/// trick (Phoenix -25) goes to the player who went out and the next active
/// player after them leads.
void main() {
  final engine = GameEngineImpl(random: Random(4));

  /// The first lead of a round, with the leader holding only the Phoenix
  /// and the others the cards of [others] (in seat order after it).
  /// Returns the state and the leader's index.
  Future<(GameEngineState, int)> phoenixLead(List<List<Card>> others) async {
    final state = engine.createGame(
      gameId: 'phoenix_out',
      players: _players,
      targetScore: 1000000,
    );
    engine.startGame(state);
    final agents = {for (final p in _players) p.id: SmartAiAgent(p.id)};
    while (true) {
      final request = AgentDecisions.next(engine, state);
      if (request == null) fail('no pending decision');
      if (request is TurnRequest) break;
      final action = await AgentDecisions.resolve(
        request,
        agents[request.playerId]!,
        engine.buildSnapshot(state),
        state,
      );
      if (action != null) engine.applyAction(state, action);
    }
    final leader = state.currentPlayerIndex;
    state.hands[state.players[leader].id] = [_phoenix];
    for (var i = 0; i < 3; i++) {
      state.hands[state.players[(leader + 1 + i) % 4].id] = others[i];
    }
    engine.applyAction(
      state,
      PlayTurnAction(playerId: state.players[leader].id, cards: [_phoenix]),
    );
    return (state, leader);
  }

  String idAt(GameEngineState state, int index) => state.players[index % 4].id;

  test('when all pass, the out player takes the trick and the next player '
      'leads', () async {
    final (state, leader) = await phoenixLead([
      [Card(CardFace.three, CardColor.red), Card(CardFace.nine, CardColor.red)],
      [Card(CardFace.five, CardColor.green)],
      [
        Card(CardFace.seven, CardColor.blue),
        Card(CardFace.king, CardColor.blue),
      ],
    ]);
    final out = idAt(state, leader);
    expect(state.finishedPlayers, contains(out));
    final before = Map.of(state.scoreTracker.state.playerRoundPoints);

    for (var i = 1; i <= 3; i++) {
      expect(state.currentPlayerIndex, (leader + i) % 4);
      engine.applyAction(state, PassAction(playerId: idAt(state, leader + i)));
    }

    final points = state.scoreTracker.state.playerRoundPoints;
    expect(points[out], (before[out] ?? 0) - 25);
    for (var i = 1; i <= 3; i++) {
      final id = idAt(state, leader + i);
      expect(points[id] ?? 0, before[id] ?? 0, reason: '$id unchanged');
    }
    expect(state.deck.turn.type, TurnType.empty);
    expect(state.currentPlayerIndex, (leader + 1) % 4);
  });

  test('the others may still beat it', () async {
    final (state, leader) = await phoenixLead([
      [Card(CardFace.three, CardColor.red), Card(CardFace.nine, CardColor.red)],
      [Card(CardFace.five, CardColor.green)],
      [
        Card(CardFace.seven, CardColor.blue),
        Card(CardFace.king, CardColor.blue),
      ],
    ]);
    final next = idAt(state, leader + 1);
    engine.applyAction(
      state,
      PlayTurnAction(
        playerId: next,
        cards: [Card(CardFace.three, CardColor.red)],
      ),
    );
    expect(state.deck.turn.cards.single.face, CardFace.three);
    expect(state.currentPlayerIndex, (leader + 2) % 4);
  });
}
