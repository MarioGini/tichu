import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/simulation.dart';
import 'package:tichu/game/engine_state.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/services/transport/game_json.dart';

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
    state.phase = GamePhase.play;
    state.hands
      ..[0] = Hand([_king, _mahJong, Card(CardFace.two, CardColor.red)])
      ..[1] = Hand([_phoenix, Card(CardFace.three, CardColor.red)])
      ..[2] = Hand([
        Card(CardFace.ace, CardColor.red),
        Card(CardFace.four, CardColor.red),
      ])
      ..[3] = Hand([
        Card(CardFace.five, CardColor.red),
        Card(CardFace.six, CardColor.red),
      ]);
    return state;
  }

  void play(GameEngineState state, String playerId, Card card) =>
      simulationEngine.applyAction(
        state,
        PlayTurnAction(playerId: playerId, cards: [card]),
      );

  PlayerSnapshot view(GameEngineState state) =>
      GameSnapshot.of(state).viewOf(0);

  test('is the single the Phoenix was played on, over the network too', () {
    final state = start();
    play(state, testHumanId, _king);
    expect(view(state).cardUnderPhoenix, isNull);
    play(state, testOpponentLeftId, _phoenix);
    final onKing = view(state);
    expect(onKing.cardUnderPhoenix, _king);
    final json = playerSnapshotToJson(onKing);
    expect(playerSnapshotFromJson(json).cardUnderPhoenix, _king);

    play(state, testOpponentPartnerId, Card(CardFace.ace, CardColor.red));
    expect(view(state).cardUnderPhoenix, isNull);
  });

  test('tells the Mah Jong from a led Phoenix (both make it 1.5)', () {
    final onMahJong = start();
    play(onMahJong, testHumanId, _mahJong);
    play(onMahJong, testOpponentLeftId, _phoenix);
    expect(view(onMahJong).cardUnderPhoenix, _mahJong);

    final led = start()..currentSeat = 1;
    play(led, testOpponentLeftId, _phoenix);
    expect(view(led).cardUnderPhoenix, isNull);
  });
}
