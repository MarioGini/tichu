import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/engine_state.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/simulation.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/services/transport/dto/snapshot_dto.dart';

import '../utils/test_game_fixtures.dart';

final _phoenix = Card(CardFace.phoenix, CardColor.special);
final _king = Card(CardFace.king, CardColor.blue);
final _mahJong = Card(CardFace.mahJong, CardColor.special);

void main() {
  /// A round in which seat 0 is to lead and seat 1 holds the Phoenix.
  GameEngineState start() {
    final state = simulationEngine.createGame(
      gameId: 'phoenix',
      players: testPlayers,
    );
    simulationEngine.startGame(state);
    state.phase = GamePhase.play;
    state.currentPlayerIndex = 0;
    state.hands
      ..[testHumanId] = [_king, _mahJong, Card(CardFace.two, CardColor.red)]
      ..[testOpponentLeftId] = [_phoenix, Card(CardFace.three, CardColor.red)]
      ..[testOpponentPartnerId] = [
        Card(CardFace.ace, CardColor.red),
        Card(CardFace.four, CardColor.red),
      ]
      ..[testOpponentRightId] = [
        Card(CardFace.five, CardColor.red),
        Card(CardFace.six, CardColor.red),
      ];
    return state;
  }

  void play(GameEngineState state, String playerId, Card card) =>
      simulationEngine.applyAction(
        state,
        PlayTurnAction(playerId: playerId, cards: [card]),
      );

  PlayerSnapshot view(GameEngineState state) => simulationEngine
      .buildPlayerSnapshot(simulationEngine.buildSnapshot(state), testHumanId);

  test('is the single the Phoenix was played on, over the network too', () {
    final state = start();
    play(state, testHumanId, _king);
    expect(view(state).cardUnderPhoenix, isNull);
    play(state, testOpponentLeftId, _phoenix);
    final onKing = view(state);
    expect(onKing.cardUnderPhoenix, _king);
    final json = PlayerSnapshotDto.fromDomain(onKing).toJson();
    expect(PlayerSnapshotDto.fromJson(json).toDomain().cardUnderPhoenix, _king);

    play(state, testOpponentPartnerId, Card(CardFace.ace, CardColor.red));
    expect(view(state).cardUnderPhoenix, isNull);
  });

  test('tells the Mah Jong from a led Phoenix (both make it 1.5)', () {
    final onMahJong = start();
    play(onMahJong, testHumanId, _mahJong);
    play(onMahJong, testOpponentLeftId, _phoenix);
    expect(view(onMahJong).cardUnderPhoenix, _mahJong);

    final led = start()..currentPlayerIndex = 1;
    play(led, testOpponentLeftId, _phoenix);
    expect(view(led).cardUnderPhoenix, isNull);
  });
}
