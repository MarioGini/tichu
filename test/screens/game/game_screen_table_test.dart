import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/profile/game_options.dart';
import 'package:tichu/screens/game/game_screen.dart';
import 'package:tichu/screens/game/widgets/bomb_overlay.dart';
import 'package:tichu/widgets/card_widget.dart';
import 'package:tichu/widgets/opponent_display.dart';
import 'package:tichu/widgets/trick_display.dart';

import '../../utils/test_game_fixtures.dart';
import '../../utils/test_game_match_service.dart';
import '../../utils/test_table.dart';

void main() {
  group('seats', _counterclockwise);
  group('Dog', _dogDisplay);
  group('bomb overlay', _bombOverlay);
  group('bot moves', _aiConfirmation);
  group('Dragon', _dragonGiveDialog);

  testWidgets('the hand header shows how many cards the person holds', (
    tester,
  ) async {
    await TestTable.start(
      tester,
      TablePosition(
        hands: [
          [
            Card(CardFace.two, CardColor.green),
            Card(CardFace.three, CardColor.green),
            Card(CardFace.four, CardColor.green),
          ],
          [Card(CardFace.seven, CardColor.black)],
          [Card(CardFace.eight, CardColor.black)],
          [Card(CardFace.nine, CardColor.black)],
        ],
      ),
    );

    expect(
      find.descendant(
        of: find.byKey(const ValueKey('own-card-count')),
        matching: find.text('3'),
      ),
      findsOneWidget,
    );
  });
}

void _counterclockwise() {
  testWidgets('places Opponent 3 on left and Opponent 1 on right', (
    tester,
  ) async {
    final backend = FakeGameMatchService();

    await tester.pumpWidget(
      MaterialApp(
        home: GameScreen(
          matchService: backend,
          sessionHandle: backend.sessionHandle,
        ),
      ),
    );
    await tester.pump();

    backend.emit(buildPlayerSnapshot(currentPlayerId: testOpponentLeftId));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final opponent3Center = tester.getCenter(find.text('Opponent 3'));
    final opponent1Center = tester.getCenter(find.text('Opponent 1'));

    expect(opponent3Center.dx, lessThan(opponent1Center.dx));
  });

  testWidgets('highlights only the current player', (tester) async {
    final backend = FakeGameMatchService();

    await tester.pumpWidget(
      MaterialApp(
        home: GameScreen(
          matchService: backend,
          sessionHandle: backend.sessionHandle,
        ),
      ),
    );
    await tester.pump();

    OpponentDisplay opponentByName(String name) =>
        tester.widget<OpponentDisplay>(
          find.ancestor(
            of: find.text(name),
            matching: find.byType(OpponentDisplay),
          ),
        );

    // Opponent 1 is current → only Opponent 1 highlighted.
    backend.emit(buildPlayerSnapshot(currentPlayerId: testOpponentLeftId));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(opponentByName('Opponent 1').isActive, isTrue);
    expect(opponentByName('Opponent 3').isActive, isFalse);

    // Opponent 3 is current → only Opponent 3 highlighted.
    backend.emit(buildPlayerSnapshot(currentPlayerId: testOpponentRightId));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(opponentByName('Opponent 3').isActive, isTrue);
    expect(opponentByName('Opponent 1').isActive, isFalse);
  });
}

final _dog = Card(CardFace.dog, CardColor.special);

Future<FakeGameMatchService> _start(WidgetTester tester) async {
  final backend = FakeGameMatchService();
  await tester.pumpWidget(
    MaterialApp(
      home: GameScreen(
        matchService: backend,
        sessionHandle: backend.sessionHandle,
      ),
    ),
  );
  backend.emit(buildPlayerSnapshot());
  await tester.pump();
  return backend;
}

Finder _trickCard(CardFace face) => find.descendant(
  of: find.byType(TrickDisplay),
  matching: find.byWidgetPredicate(
    (widget) => widget is CardWidget && widget.card.face == face,
  ),
);

void _dogDisplay() {
  testWidgets('the Dog stays on the table until the next lead', (tester) async {
    final backend = await _start(tester);
    // The engine clears the trick at once and hands the lead on.
    backend.emit(
      buildPlayerSnapshot(
        currentPlayerId: testOpponentPartnerId,
        lastPlayedTurn: TichuTurn(TurnType.dog, [_dog]),
        playedCards: [_dog],
      ),
      revision: 2,
    );
    await tester.pump();
    expect(_trickCard(CardFace.dog), findsOneWidget);
    expect(find.text('Dog: lead to Opponent 2 (Partner)'), findsOneWidget);

    final lead = TichuTurn(TurnType.single, [
      Card(CardFace.nine, CardColor.red),
    ]);
    backend.emit(
      buildPlayerSnapshot(
        currentPlayerId: testOpponentRightId,
        deck: DeckState(lead, CardFace.none),
        lastPlayedBy: testOpponentPartnerId,
        lastPlayedTurn: lead,
        playedCards: [_dog, ...lead.cards],
      ),
      revision: 3,
    );
    await tester.pump();
    expect(_trickCard(CardFace.dog), findsNothing);
    expect(_trickCard(CardFace.nine), findsOneWidget);
  });
}

final _bomb = TichuTurn(TurnType.bomb, [
  Card(CardFace.nine, CardColor.red),
  Card(CardFace.nine, CardColor.blue),
  Card(CardFace.nine, CardColor.green),
  Card(CardFace.nine, CardColor.black),
]);

Future<void> _play(
  WidgetTester tester, {
  required String playedBy,
  required TichuTurn turn,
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
  backend.emit(buildPlayerSnapshot());
  await tester.pump();
  backend.emit(
    buildPlayerSnapshot(
      lastPlayedBy: playedBy,
      lastPlayedTurn: turn,
      playedCards: turn.cards,
    ),
    revision: 2,
  );
  await tester.pump();
}

void _bombOverlay() {
  testWidgets('a bomb shows the bomb overlay until it has run', (tester) async {
    await _play(tester, playedBy: testOpponentLeftId, turn: _bomb);
    expect(find.byType(BombOverlay), findsOneWidget);

    const frame = Duration(milliseconds: 100);
    for (var t = Duration.zero; t <= BombOverlay.duration; t += frame) {
      await tester.pump(frame);
    }
    expect(find.byType(BombOverlay), findsNothing);
  });

  testWidgets('any other play shows no bomb overlay', (tester) async {
    await _play(
      tester,
      playedBy: testOpponentLeftId,
      turn: TichuTurn(TurnType.single, [Card(CardFace.nine, CardColor.red)]),
    );
    expect(find.byType(BombOverlay), findsNothing);
  });
}

void _aiConfirmation() {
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

void _dragonGiveDialog() {
  testWidgets('shows dragon recipients as left then right from player view', (
    tester,
  ) async {
    // The person wins a trick with the Dragon: everyone passes on it.
    final backend = await TestTable.start(
      tester,
      TablePosition(
        hands: [
          [
            Card(CardFace.dragon, CardColor.special),
            Card(CardFace.two, CardColor.red),
          ],
          [Card(CardFace.seven, CardColor.black)],
          [Card(CardFace.eight, CardColor.black)],
          [Card(CardFace.nine, CardColor.black)],
        ],
      ),
    );
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is CardWidget && w.card.face == CardFace.dragon,
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    // The bots pass, and the dialog opens.
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('Who receives the dragon?'), findsOneWidget);

    final opponent3Button = find.widgetWithText(TextButton, 'Bot 3');
    final opponent1Button = find.widgetWithText(TextButton, 'Bot 1');
    expect(opponent3Button, findsOneWidget);
    expect(opponent1Button, findsOneWidget);

    final opponent3Dx = tester.getTopLeft(opponent3Button).dx;
    final opponent1Dx = tester.getTopLeft(opponent1Button).dx;
    expect(opponent3Dx, lessThan(opponent1Dx));

    await tester.tap(opponent3Button);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    final giveDragonActions = backend.actions.whereType<GiveDragonAction>();
    expect(giveDragonActions, hasLength(1));
    expect(giveDragonActions.single.targetPlayerId, backend.playerAt(3));
  });
  testWidgets('gives the dragon to the opponent who is out without asking', (
    tester,
  ) async {
    // Bot 1 goes out on the person's three; the person then wins the trick
    // with the Dragon.
    final backend = await TestTable.start(
      tester,
      TablePosition(
        hands: [
          [
            Card(CardFace.dragon, CardColor.special),
            Card(CardFace.two, CardColor.red),
          ],
          [Card(CardFace.seven, CardColor.black)],
          [Card(CardFace.eight, CardColor.black)],
          [Card(CardFace.nine, CardColor.black)],
        ],
        trick: [Card(CardFace.three, CardColor.green)],
        trickBySeat: 0,
        toMove: 1,
      ),
      scripts: {
        1: [
          [Card(CardFace.seven, CardColor.black)],
        ],
      },
    );
    // Bot 1 goes out, the others pass; the Dragon, the only card that
    // beats the seven, comes preselected.
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('Who receives the dragon?'), findsNothing);
    final giveDragonActions = backend.actions.whereType<GiveDragonAction>();
    expect(giveDragonActions, hasLength(1));
    expect(giveDragonActions.single.targetPlayerId, backend.playerAt(1));
  });
}
