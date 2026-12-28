import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/profile/game_options.dart';
import 'package:tichu/screens/game/game_screen.dart';
import 'package:tichu/widgets/card_widget.dart';

import '../../utils/test_game_fixtures.dart';
import '../../utils/test_game_match_service.dart';

Future<FakeGameMatchService> _start(
  WidgetTester tester,
  PlayerSnapshot snapshot, {
  bool aiSuggestionEnabled = false,
}) async {
  await tester.binding.setSurfaceSize(const Size(1400, 1000));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final backend = FakeGameMatchService();
  await tester.pumpWidget(
    MaterialApp(
      home: GameScreen(
        matchService: backend,
        sessionHandle: backend.sessionHandle,
        options: GameOptions(aiSuggestionEnabled: aiSuggestionEnabled),
        optionsStore: InMemoryGameOptionsStore(),
      ),
    ),
  );
  backend.emit(snapshot);
  await tester.pump();
  await tester.pump();
  return backend;
}

PlayerSnapshot _answer(
  TichuTurn trick, {
  required List<Card> hand,
  String currentPlayerId = testHumanId,
}) => buildPlayerSnapshot(
  hand: hand,
  deck: DeckState(trick, CardFace.none),
  currentPlayerId: currentPlayerId,
  lastPlayedBy: testOpponentRightId,
  lastPlayedTurn: trick,
);

TichuTurn _single(CardFace face) => getTurn([Card(face, CardColor.black)]);

Set<CardFace> _selected(WidgetTester tester) => {
  for (final card in tester.widgetList<CardWidget>(find.byType(CardWidget)))
    if (card.isSelected) card.card.face,
};

/// Leaves the table while the answer to the last action is outstanding,
/// then lets the answer come.
Future<void> _leaveBeforeTheAnswer(
  WidgetTester tester,
  Completer<void> answer,
) async {
  await tester.pumpWidget(const SizedBox());
  answer.complete();
  await tester.pump();
  expect(tester.takeException(), isNull);
}

void main() {
  final hand = [
    Card(CardFace.two, CardColor.green),
    Card(CardFace.king, CardColor.red),
  ];

  testWidgets('leaving before a play or a pass is answered is no error', (
    tester,
  ) async {
    for (final keys in [
      [LogicalKeyboardKey.keyK, LogicalKeyboardKey.enter],
      [LogicalKeyboardKey.keyP],
    ]) {
      final backend = await _start(
        tester,
        _answer(_single(CardFace.five), hand: hand),
      );
      final answer = backend.holdAnswers = Completer<void>();
      for (final key in keys) {
        await tester.sendKeyEvent(key);
      }
      await tester.pump();
      expect(backend.actions, hasLength(1));
      await _leaveBeforeTheAnswer(tester, answer);
    }
  });

  testWidgets('leaving before a bomb is answered is no error', (tester) async {
    final backend = await _start(
      tester,
      buildPlayerSnapshot(
        hand: [
          for (final color in CardColor.values)
            if (color != CardColor.special) Card(CardFace.nine, color),
          Card(CardFace.two, CardColor.green),
        ],
        deck: DeckState(_single(CardFace.five), CardFace.none),
        hasBombInHand: true,
        canBomb: true,
      ),
    );
    final answer = backend.holdAnswers = Completer<void>();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.pump();
    expect(backend.actions.single, isA<PlayTurnAction>());
    await _leaveBeforeTheAnswer(tester, answer);
  });

  testWidgets('leaving before a schupf is answered is no error', (
    tester,
  ) async {
    final backend = await _start(
      tester,
      buildPlayerSnapshot(phase: GamePhase.schupf),
    );
    final answer = backend.holdAnswers = Completer<void>();
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byType(Draggable<Card>).first);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('Schupf'));
    await tester.pump();
    expect(backend.actions.single, isA<SchupfAction>());
    await _leaveBeforeTheAnswer(tester, answer);
  });

  testWidgets('a suggested play goes when the trick is no longer ours', (
    tester,
  ) async {
    final hand = [
      Card(CardFace.two, CardColor.green),
      Card(CardFace.six, CardColor.red),
      Card(CardFace.nine, CardColor.blue),
      Card(CardFace.ace, CardColor.red),
    ];
    final backend = await _start(
      tester,
      _answer(_single(CardFace.five), hand: hand),
      aiSuggestionEnabled: true,
    );
    expect(_selected(tester), hasLength(1));

    // Someone bombs out of turn; the hand stays as it was.
    final bomb = getTurn([
      for (final color in CardColor.values)
        if (color != CardColor.special) Card(CardFace.ten, color),
    ]);
    backend.emit(
      _answer(bomb, hand: hand, currentPlayerId: testOpponentLeftId),
      revision: 2,
    );
    await tester.pump();
    await tester.pump();
    expect(_selected(tester), isEmpty);
  });
}
