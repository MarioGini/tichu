import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/screens/game/game_screen.dart';

import '../../utils/test_game_fixtures.dart';
import '../../utils/test_game_match_service.dart';

final _straight = TichuTurn(TurnType.straight, [
  for (final face in [
    CardFace.two,
    CardFace.three,
    CardFace.four,
    CardFace.five,
    CardFace.six,
  ])
    Card(face, CardColor.red),
]);

Future<FakeGameMatchService> _start(
  WidgetTester tester, {
  required List<Card> hand,
  required TichuTurn trick,
  String label = 'On',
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
  if (label != 'On') {
    // Choose the mode while it is not the player's turn.
    backend.emit(buildPlayerSnapshot(currentPlayerId: testOpponentLeftId));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.settings));
    await tester.pumpAndSettle();
    await tester.tap(find.text(label));
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
  }
  backend.emit(
    buildPlayerSnapshot(
      currentPlayerId: testHumanId,
      hand: hand,
      deck: DeckState(trick, CardFace.none),
    ),
  );
  await tester.pump();
  return backend;
}

void main() {
  testWidgets(
    'autopass is on by default: passes when no card beats the trick',
    (tester) async {
      final backend = await _start(
        tester,
        hand: [Card(CardFace.two, CardColor.green)],
        trick: TichuTurn(TurnType.single, [Card(CardFace.ace, CardColor.red)]),
      );

      await tester.pump(Duration.zero);
      expect(backend.actions.whereType<PassAction>(), hasLength(1));
    },
  );

  testWidgets('passes right away when holding too few cards', (tester) async {
    final backend = await _start(
      tester,
      hand: [
        Card(CardFace.two, CardColor.green),
        Card(CardFace.three, CardColor.green),
      ],
      trick: _straight,
    );

    await tester.pump(Duration.zero);
    expect(backend.actions.whereType<PassAction>(), hasLength(1));
  });

  testWidgets('limited passes after a delay like a pass by hand', (
    tester,
  ) async {
    final backend = await _start(
      tester,
      hand: [
        Card(CardFace.two, CardColor.green),
        Card(CardFace.three, CardColor.green),
      ],
      trick: _straight,
      label: 'Limited',
    );

    await tester.pump(const Duration(milliseconds: 700));
    expect(backend.actions.whereType<PassAction>(), isEmpty);

    await tester.pump(const Duration(milliseconds: 800));
    expect(backend.actions.whereType<PassAction>(), hasLength(1));
  });

  testWidgets('does not pass when a card beats the trick', (tester) async {
    final backend = await _start(
      tester,
      hand: [Card(CardFace.ace, CardColor.green)],
      trick: TichuTurn(TurnType.single, [Card(CardFace.two, CardColor.red)]),
    );

    await tester.pump(const Duration(seconds: 2));
    expect(backend.actions.whereType<PassAction>(), isEmpty);
  });

  testWidgets('a pass by hand is not followed by another', (tester) async {
    final backend = await _start(
      tester,
      hand: [
        Card(CardFace.two, CardColor.green),
        Card(CardFace.three, CardColor.green),
      ],
      trick: _straight,
    );

    await tester.tap(find.widgetWithText(ElevatedButton, 'Pass'));
    await tester.pump(const Duration(seconds: 2));
    expect(backend.actions.whereType<PassAction>(), hasLength(1));
  });
}
