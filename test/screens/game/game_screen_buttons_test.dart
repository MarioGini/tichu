import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/screens/game/game_screen.dart';

import '../../utils/test_game_fixtures.dart';
import '../../utils/test_game_match_service.dart';
import '../../utils/test_table.dart';

void main() {
  group('action bar', _actionBarPhaseVisibility);
  group('bomb button', _bombButton);
  group('pass button', _passButton);
  group('Tichu button', _tichuButtonVisibility);
}

void _actionBarPhaseVisibility() {
  testWidgets('hides action bar during schupf phase', (tester) async {
    final backend = FakeGameMatchService();
    await tester.pumpWidget(
      MaterialApp(
        home: GameScreen(
          matchService: backend,
          sessionHandle: backend.sessionHandle,
        ),
      ),
    );

    backend.emit(
      buildPlayerSnapshot(
        phase: GamePhase.schupf,
        currentPlayerId: testHumanId,
      ),
    );
    await tester.pump();

    expect(find.text('Bomb'), findsNothing);
    expect(find.text('Pass'), findsNothing);
    expect(find.text('PLAY'), findsNothing);
  });

  testWidgets('shows action bar during play phase', (tester) async {
    final backend = FakeGameMatchService();
    await tester.pumpWidget(
      MaterialApp(
        home: GameScreen(
          matchService: backend,
          sessionHandle: backend.sessionHandle,
        ),
      ),
    );

    backend.emit(buildPlayerSnapshot(currentPlayerId: testHumanId));
    await tester.pump();

    expect(find.text('Bomb'), findsNothing);
    expect(find.text('Pass'), findsOneWidget);
    expect(find.text('PLAY'), findsOneWidget);
  });
}

void _bombButton() {
  testWidgets('enables bomb button when hand contains bomb', (tester) async {
    final bombHand = [
      Card(CardFace.five, CardColor.red),
      Card(CardFace.five, CardColor.blue),
      Card(CardFace.five, CardColor.green),
      Card(CardFace.five, CardColor.black),
      Card(CardFace.two, CardColor.red),
    ];

    // The left opponent's turn, on a trick from the right opponent.
    await TestTable.start(
      tester,
      TablePosition(
        hands: [
          bombHand,
          [Card(CardFace.seven, CardColor.black)],
          [Card(CardFace.eight, CardColor.black)],
          [Card(CardFace.nine, CardColor.black)],
        ],
        trick: [Card(CardFace.three, CardColor.green)],
        toMove: 1,
      ),
      opponentDelaySeconds: 5,
    );

    final bombButtonFinder = find.widgetWithText(OutlinedButton, 'Bomb');
    expect(bombButtonFinder, findsOneWidget);

    final bombButton = tester.widget<OutlinedButton>(bombButtonFinder);
    expect(bombButton.onPressed, isNotNull);
  });
}

void _passButton() {
  testWidgets('disables pass button when active wish can be fulfilled', (
    tester,
  ) async {
    await TestTable.start(
      tester,
      TablePosition(
        hands: [
          [Card(CardFace.ace, CardColor.green)],
          [Card(CardFace.seven, CardColor.black)],
          [Card(CardFace.eight, CardColor.black)],
          [Card(CardFace.nine, CardColor.black)],
        ],
        trick: [Card(CardFace.king, CardColor.red)],
        wish: CardFace.ace,
      ),
    );

    final passButtonFinder = find.widgetWithText(OutlinedButton, 'Pass');
    expect(passButtonFinder, findsOneWidget);

    final passButton = tester.widget<OutlinedButton>(passButtonFinder);
    expect(passButton.onPressed, isNull);
  });
}

void _tichuButtonVisibility() {
  testWidgets('shows and enables Tichu while eligible even off-turn', (
    tester,
  ) async {
    // The left opponent leads; the person has not played a card yet.
    final backend = await TestTable.start(
      tester,
      TablePosition(
        hands: [
          [
            Card(CardFace.two, CardColor.red),
            Card(CardFace.three, CardColor.blue),
          ],
          [Card(CardFace.seven, CardColor.black)],
          [Card(CardFace.eight, CardColor.black)],
          [Card(CardFace.nine, CardColor.black)],
        ],
        toMove: 1,
      ),
      opponentDelaySeconds: 5,
    );

    final tichuButtonFinder = find.widgetWithText(OutlinedButton, 'Tichu');
    expect(tichuButtonFinder, findsOneWidget);

    final tichuButton = tester.widget<OutlinedButton>(tichuButtonFinder);
    expect(tichuButton.onPressed, isNotNull);

    await tester.tap(tichuButtonFinder);
    await tester.pump();

    expect(backend.actions.whereType<CallTichuAction>(), hasLength(1));
  });
}
