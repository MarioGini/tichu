import 'dart:async';

import 'package:flutter/services.dart';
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

      await tester.pump(const Duration(milliseconds: 700));
      expect(backend.actions.whereType<PassAction>(), isEmpty);

      await tester.pump(const Duration(milliseconds: 800));
      expect(backend.actions.whereType<PassAction>(), hasLength(1));
    },
  );

  testWidgets('passes after the delay when holding too few cards', (
    tester,
  ) async {
    final backend = await _start(
      tester,
      hand: [
        Card(CardFace.two, CardColor.green),
        Card(CardFace.three, CardColor.green),
      ],
      trick: _straight,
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

  testWidgets('a pass by hand during the delay is not followed by another', (
    tester,
  ) async {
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

  testWidgets(
    'passes when the turn comes back before the own action returns (bots answer first)',
    (tester) async {
      final backend = await _start(
        tester,
        // A lone card that beats the trick is selected on its own.
        hand: [Card(CardFace.ace, CardColor.green)],
        trick: TichuTurn(TurnType.single, [Card(CardFace.two, CardColor.red)]),
      );
      final botsDone = Completer<void>();
      backend.onSubmitAction = (_) async {
        // The bots answer with a higher single before the play returns.
        backend.emit(
          buildPlayerSnapshot(
            currentPlayerId: testHumanId,
            hand: [Card(CardFace.eight, CardColor.green)],
            deck: DeckState(
              TichuTurn(TurnType.single, [Card(CardFace.king, CardColor.red)]),
              CardFace.none,
            ),
          ),
        );
        await botsDone.future;
      };

      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(backend.actions.whereType<PlayTurnAction>(), hasLength(1));
      botsDone.complete();
      await tester.pump(const Duration(seconds: 2));
      expect(backend.actions.whereType<PassAction>(), hasLength(1));
    },
  );
}
