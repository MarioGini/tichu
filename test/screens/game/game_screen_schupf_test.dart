import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/screens/game/game_screen.dart';
import 'package:tichu/widgets/card_widget.dart';

import '../../utils/test_game_fixtures.dart';
import '../../utils/test_game_match_service.dart';

void main() {
  group('schupf receipts', _schupfAcknowledgeFlow);
  group('schupf order', _schupfOrder);
  group('schupf sent', _schupfSent);
}

Future<FakeGameMatchService> _openScreen(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(1400, 1000));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final backend = FakeGameMatchService();
  await tester.pumpWidget(
    MaterialApp(
      home: GameScreen(
        matchService: backend,
        sessionHandle: backend.sessionHandle,
      ),
    ),
  );
  return backend;
}

/// Taps the first three cards of the hand into the slots.
Future<void> _pickThree(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.tap(find.byType(Draggable<Card>).first);
    await tester.pump();
  }
}

void _schupfAcknowledgeFlow() {
  testWidgets('PLAY on schupf receipts hides panel immediately', (
    tester,
  ) async {
    final backend = await _openScreen(tester);

    backend.emit(
      buildPlayerSnapshot(
        phase: GamePhase.schupf,
        currentPlayerId: testOpponentLeftId,
        schupfCompletedPlayers: const <String>[testHumanId],
        schupfReceipts: [
          SchupfReceipt(
            fromPlayerId: testOpponentLeftId,
            direction: SchupfDirection.left,
            card: Card(CardFace.five, CardColor.red),
          ),
          SchupfReceipt(
            fromPlayerId: testOpponentPartnerId,
            direction: SchupfDirection.partner,
            card: Card(CardFace.six, CardColor.blue),
          ),
          SchupfReceipt(
            fromPlayerId: testOpponentRightId,
            direction: SchupfDirection.right,
            card: Card(CardFace.seven, CardColor.green),
          ),
        ],
      ),
    );
    await tester.pump();

    expect(find.text('Schupf received'), findsOneWidget);
    expect(find.text('Bomb'), findsNothing);
    expect(find.text('Pass'), findsNothing);
    expect(find.text('PLAY'), findsOneWidget);

    final playButton = tester.widget<ButtonStyleButton>(
      find.ancestor(
        of: find.text('PLAY'),
        matching: find.bySubtype<ButtonStyleButton>(),
      ),
    );
    playButton.onPressed!.call();
    await tester.pump();

    expect(find.text('Schupf received'), findsNothing);
    expect(find.text('Accepting…'), findsNothing);
  });
}

void _schupfOrder() {
  testWidgets('quick schupf assign fills left then partner then right', (
    tester,
  ) async {
    final backend = await _openScreen(tester);

    final hand = [
      Card(CardFace.four, CardColor.red),
      Card(CardFace.three, CardColor.blue),
      Card(CardFace.two, CardColor.green),
    ];

    backend.emit(
      buildPlayerSnapshot(
        hand: hand,
        currentPlayerId: testHumanId,
        phase: GamePhase.schupf,
      ),
    );

    await tester.pump();

    await _pickThree(tester);

    Finder cardFinder(Card card) => find.byWidgetPredicate(
      (widget) => widget is CardWidget && widget.card == card,
    );

    final firstCenter = tester.getCenter(cardFinder(hand[0]));
    final secondCenter = tester.getCenter(cardFinder(hand[1]));
    final thirdCenter = tester.getCenter(cardFinder(hand[2]));

    expect(firstCenter.dx, lessThan(secondCenter.dx));
    expect(secondCenter.dx, lessThan(thirdCenter.dx));
  });
}

void _schupfSent() {
  testWidgets('its late answer does not bring the schupf back', (tester) async {
    final backend = await _openScreen(tester);
    final hand = [
      for (final face in [CardFace.two, CardFace.three, CardFace.four])
        Card(face, CardColor.red),
      Card(CardFace.ace, CardColor.blue),
    ];
    backend.emit(buildPlayerSnapshot(hand: hand, phase: GamePhase.schupf));
    await tester.pump();
    await _pickThree(tester);
    final answer = backend.holdAnswers = Completer<void>();
    await tester.tap(find.text('Schupf'));
    expect(backend.actions, [isA<SchupfAction>()]);

    // Waiting for the others: only the card that was kept is in the hand.
    backend.emit(
      buildPlayerSnapshot(
        hand: hand,
        phase: GamePhase.schupf,
        schupfCompletedPlayers: const [testHumanId],
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.text('Schupf received'), findsOneWidget);
    expect(tester.widget<CardWidget>(find.byType(CardWidget)).card, hand.first);

    backend.emit(
      buildPlayerSnapshot(
        schupfReceipts: [
          SchupfReceipt(
            fromPlayerId: testOpponentLeftId,
            direction: SchupfDirection.left,
            card: Card(CardFace.two, CardColor.red),
          ),
        ],
      ),
    );
    await tester.pump();
    await tester.tap(find.text('PLAY'));
    backend.emit(buildPlayerSnapshot());
    await tester.pump();
    expect(find.text('Schupf received'), findsNothing);

    answer.complete();
    await tester.pump();
    await tester.pump();
    expect(find.text('Schupf received'), findsNothing);
  });
}
