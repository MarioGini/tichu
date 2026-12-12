import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/profile/game_options.dart';
import 'package:tichu/screens/game/game_screen.dart';

import '../../utils/test_game_fixtures.dart';
import '../../utils/test_game_match_service.dart';

void main() {
  testWidgets('shows pending opponent cards before confirmation', (
    tester,
  ) async {
    final backend = FakeGameMatchService();

    await tester.pumpWidget(
      MaterialApp(
        home: GameScreen(
          options: const GameOptions(opponentDelaySeconds: 0.001),
          optionsStore: InMemoryGameOptionsStore(),
          matchService: backend,
          sessionHandle: backend.sessionHandle,
        ),
      ),
    );

    final pendingCards = [
      Card(CardFace.five, CardColor.red),
      Card(CardFace.five, CardColor.blue),
    ];

    backend.emit(
      buildPlayerSnapshot(
        pendingOpponentPlayerId: testOpponentLeftId,
        pendingOpponentCards: pendingCards,
        opponentAwaitingConfirmation: true,
      ),
    );

    await tester.pump();

    expect(backend.actions.whereType<ConfirmOpponentTurnAction>().length, 0);

    backend.emit(
      buildPlayerSnapshot(
        deck: DeckState(TichuTurn(TurnType.pair, pendingCards), CardFace.none),
        currentPlayerId: testHumanId,
      ),
    );

    await tester.pump();

    expect(find.text('No cards on table'), findsNothing);
  });

  testWidgets('auto-confirms repeated identical pending passes', (
    tester,
  ) async {
    final backend = FakeGameMatchService();

    await tester.pumpWidget(
      MaterialApp(
        home: GameScreen(
          options: const GameOptions(opponentDelaySeconds: 0.001),
          optionsStore: InMemoryGameOptionsStore(),
          matchService: backend,
          sessionHandle: backend.sessionHandle,
        ),
      ),
    );

    backend.emit(
      buildPlayerSnapshot(
        pendingOpponentPlayerId: testOpponentLeftId,
        pendingOpponentCards: const [],
        pendingOpponentPass: true,
        opponentAwaitingConfirmation: true,
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));

    expect(backend.actions.whereType<ConfirmOpponentTurnAction>().length, 1);

    backend.emit(buildPlayerSnapshot(currentPlayerId: testHumanId));
    await tester.pump();

    backend.emit(
      buildPlayerSnapshot(
        pendingOpponentPlayerId: testOpponentLeftId,
        pendingOpponentCards: const [],
        pendingOpponentPass: true,
        opponentAwaitingConfirmation: true,
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));

    expect(backend.actions.whereType<ConfirmOpponentTurnAction>().length, 2);
  });
}
