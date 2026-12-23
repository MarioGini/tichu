import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/profile/game_options.dart';
import 'package:tichu/screens/game/game_screen.dart';
import 'package:tichu/screens/game/round_summary_screen.dart';
import 'package:tichu/screens/game/widgets/tichu_celebration_overlay.dart';
import 'package:tichu/screens/game/widgets/tichu_out_overlay.dart';

import '../../utils/test_game_fixtures.dart';
import '../../utils/test_game_match_service.dart';

Future<FakeGameMatchService> _goOut(
  WidgetTester tester, {
  required String outId,
  required Map<String, TichuCall> calls,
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
      scoreState: ScoreState.initial().copyWith(tichuCalls: calls),
    ),
  );
  await tester.pump();
  backend.emit(
    buildPlayerSnapshot(
      scoreState: ScoreState.initial().copyWith(
        tichuCalls: calls,
        finishOrder: [outId],
      ),
    ),
    revision: 2,
  );
  await tester.pump();
  return backend;
}

/// Plays the score states in turn, starting from no one out.
Future<void> _play(
  WidgetTester tester, {
  required Map<String, TichuCall> calls,
  required List<ScoreState> states,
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
      scoreState: ScoreState.initial().copyWith(tichuCalls: calls),
    ),
  );
  await tester.pump();
  for (final (i, state) in states.indexed) {
    backend.emit(
      buildPlayerSnapshot(scoreState: state.copyWith(tichuCalls: calls)),
      revision: i + 2,
    );
    await tester.pump();
  }
}

/// We (the local player and the partner) went out first and second.
const List<String> _ourMatch = [testOpponentPartnerId, testHumanId];

/// Lets the overlay's animation run past [duration], frame by frame.
Future<void> _pumpFor(WidgetTester tester, Duration duration) async {
  const frame = Duration(milliseconds: 100);
  for (var t = Duration.zero; t <= duration + frame; t += frame) {
    await tester.pump(frame);
  }
}

void main() {
  testWidgets('partner going out on Tichu celebrates right away', (
    tester,
  ) async {
    await _goOut(
      tester,
      outId: testOpponentPartnerId,
      calls: {testOpponentPartnerId: TichuCall.tichu},
    );
    final overlay = tester.widget<TichuOutOverlay>(
      find.byType(TichuOutOverlay),
    );
    expect(overlay.isPositive, isTrue);
    expect(overlay.celebration, Celebration.tichu);

    await _pumpFor(tester, Celebration.tichu.duration);
    expect(find.byType(TichuOutOverlay), findsNothing);
  });

  testWidgets('opponent going out on Grand Tichu is a notification', (
    tester,
  ) async {
    await _goOut(
      tester,
      outId: testOpponentLeftId,
      calls: {testOpponentLeftId: TichuCall.grandTichu},
    );
    final overlay = tester.widget<TichuOutOverlay>(
      find.byType(TichuOutOverlay),
    );
    expect(overlay.isPositive, isFalse);
    expect(overlay.celebration, Celebration.grandTichu);

    await _pumpFor(tester, TichuOutOverlay.notificationDuration);
    expect(find.byType(TichuOutOverlay), findsNothing);
  });

  testWidgets('going out without a call shows nothing', (tester) async {
    await _goOut(
      tester,
      outId: testOpponentLeftId,
      calls: {testOpponentPartnerId: TichuCall.tichu},
    );
    expect(find.byType(TichuOutOverlay), findsNothing);
  });

  testWidgets('a Tichu that becomes a match is one Tichu match overlay', (
    tester,
  ) async {
    await _play(
      tester,
      calls: {testOpponentPartnerId: TichuCall.grandTichu},
      states: [
        ScoreState.initial().copyWith(finishOrder: [testOpponentPartnerId]),
        ScoreState.initial().copyWith(finishOrder: _ourMatch),
      ],
    );
    final overlay = tester.widget<TichuOutOverlay>(
      find.byType(TichuOutOverlay),
    );
    expect(overlay.celebration, Celebration.grandTichuMatch);
    expect(overlay.isPositive, isTrue);

    await _pumpFor(tester, Celebration.grandTichuMatch.duration);
    expect(find.byType(TichuOutOverlay), findsNothing);
  });

  testWidgets('a match without a call is a match overlay', (tester) async {
    await _play(
      tester,
      calls: const {},
      states: [
        ScoreState.initial().copyWith(finishOrder: [testOpponentPartnerId]),
        ScoreState.initial().copyWith(finishOrder: _ourMatch),
      ],
    );
    expect(
      tester.widget<TichuOutOverlay>(find.byType(TichuOutOverlay)).celebration,
      Celebration.match,
    );
  });

  testWidgets('the game end waits for the Tichu match overlay', (tester) async {
    await _play(
      tester,
      calls: {testOpponentPartnerId: TichuCall.grandTichu},
      states: [
        ScoreState.initial().copyWith(finishOrder: [testOpponentPartnerId]),
        ScoreState.initial().copyWith(
          finishOrder: [..._ourMatch, testOpponentLeftId, testOpponentRightId],
          roundComplete: true,
          gameComplete: true,
          winningTeam: 0,
          teamOneTotal: 1000,
        ),
      ],
    );
    expect(find.byType(TichuOutOverlay), findsOneWidget);
    expect(find.byType(TichuCelebrationOverlay), findsNothing);

    await _pumpFor(tester, Celebration.grandTichuMatch.duration);
    expect(find.byType(TichuOutOverlay), findsNothing);
    // The finished table stays up until "Continue to score".
    expect(
      find.text('You and Opponent 2 (Partner) win the game!'),
      findsNothing,
    );
    await tester.tap(find.text('Continue to score'));
    await tester.pump();
    await tester.pump();
    expect(
      find.text('You and Opponent 2 (Partner) win the game!'),
      findsOneWidget,
    );

    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.byType(RoundSummaryScreen), findsOneWidget);
  });

  testWidgets('no one plays while a celebration runs', (tester) async {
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
    const calls = {testOpponentPartnerId: TichuCall.tichu};
    backend.emit(
      buildPlayerSnapshot(
        scoreState: ScoreState.initial().copyWith(tichuCalls: calls),
      ),
    );
    await tester.pump();
    // The partner goes out on Tichu; the left opponent's move is next.
    backend.emit(
      buildPlayerSnapshot(
        scoreState: ScoreState.initial().copyWith(
          tichuCalls: calls,
          finishOrder: [testOpponentPartnerId],
        ),
        pendingOpponentPlayerId: testOpponentLeftId,
        pendingOpponentCards: [Card(CardFace.five, CardColor.red)],
        opponentAwaitingConfirmation: true,
      ),
      revision: 2,
    );
    await tester.pump();
    expect(find.byType(TichuOutOverlay), findsOneWidget);
    expect(find.byType(ModalBarrier), findsWidgets);

    await tester.pump(const Duration(seconds: 1));
    expect(backend.actions.whereType<ConfirmOpponentTurnAction>(), isEmpty);

    await _pumpFor(tester, Celebration.tichu.duration);
    expect(find.byType(TichuOutOverlay), findsNothing);
    expect(
      backend.actions.whereType<ConfirmOpponentTurnAction>(),
      hasLength(1),
    );
  });
}
