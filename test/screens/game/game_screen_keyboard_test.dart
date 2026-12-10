import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/screens/game/game_screen.dart';
import 'package:tichu/screens/game/widgets/keyboard_help_overlay.dart';
import 'package:tichu/widgets/card_widget.dart';

import '../../utils/test_game_fixtures.dart';
import '../../utils/test_game_match_service.dart';

Future<FakeGameMatchService> _start(
  WidgetTester tester, {
  required List<Card> hand,
  TichuTurn? trick,
}) async {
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
      currentPlayerId: testHumanId,
      hand: hand,
      deck: trick == null ? null : DeckState(trick, CardFace.none),
    ),
  );
  await tester.pump();
  // Let the post-frame focus request settle.
  await tester.pump();
  return backend;
}

List<PlayTurnAction> _plays(FakeGameMatchService backend) =>
    backend.actions.whereType<PlayTurnAction>().toList();

void main() {
  testWidgets('a rank key selects a card of that rank, Enter plays', (
    tester,
  ) async {
    final backend = await _start(
      tester,
      hand: [
        Card(CardFace.two, CardColor.green),
        Card(CardFace.five, CardColor.red),
        Card(CardFace.five, CardColor.blue),
      ],
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.digit5);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit5);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    final plays = _plays(backend);
    expect(plays, hasLength(1));
    expect(plays.single.cards.map((card) => card.face), [
      CardFace.five,
      CardFace.five,
    ]);
  });

  testWidgets('a rank key deselects once all cards of the rank are selected', (
    tester,
  ) async {
    final backend = await _start(
      tester,
      hand: [
        Card(CardFace.two, CardColor.green),
        Card(CardFace.king, CardColor.red),
      ],
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(_plays(backend).single.cards.single.face, CardFace.two);
  });

  testWidgets('arrow keys move the cursor and Space selects', (tester) async {
    final backend = await _start(
      tester,
      hand: [
        Card(CardFace.two, CardColor.green),
        Card(CardFace.ace, CardColor.red),
      ],
    );

    // The cursor starts at the far end of the hand the arrow points from.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(
      tester
          .widgetList<CardWidget>(find.byType(CardWidget))
          .where((card) => card.hasCursor),
      hasLength(1),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(_plays(backend).single.cards, hasLength(1));
  });

  testWidgets('Escape clears the selection', (tester) async {
    // Two cards: a single card left is selected on its own.
    final backend = await _start(
      tester,
      hand: [
        Card(CardFace.ace, CardColor.red),
        Card(CardFace.two, CardColor.red),
      ],
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(_plays(backend), isEmpty);
    expect(
      find.text('Select cards first: arrow keys and Space, or a rank key.'),
      findsOneWidget,
    );
  });

  testWidgets('P passes', (tester) async {
    final backend = await _start(
      tester,
      hand: [Card(CardFace.two, CardColor.red)],
      trick: TichuTurn(TurnType.single, [Card(CardFace.ace, CardColor.green)]),
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
    await tester.pump(const Duration(seconds: 2));

    expect(backend.actions.whereType<PassAction>(), hasLength(1));
  });

  testWidgets('` shows the keyboard help, ` or Esc hides it', (tester) async {
    await _start(tester, hand: [Card(CardFace.ace, CardColor.red)]);
    expect(find.byType(KeyboardHelpOverlay), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.backquote);
    await tester.pump();
    expect(find.text('Keyboard shortcuts'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.backquote);
    await tester.pump();
    expect(find.byType(KeyboardHelpOverlay), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.backquote);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.byType(KeyboardHelpOverlay), findsNothing);
  });

  testWidgets('the game stays playable with the help shown', (tester) async {
    final backend = await _start(
      tester,
      hand: [
        Card(CardFace.ace, CardColor.red),
        Card(CardFace.two, CardColor.red),
      ],
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.backquote);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(_plays(backend), hasLength(1));
    expect(find.byType(KeyboardHelpOverlay), findsOneWidget);

    // A click anywhere closes it.
    await tester.tapAt(const Offset(5, 300));
    await tester.pump();
    expect(find.byType(KeyboardHelpOverlay), findsNothing);
  });
}
