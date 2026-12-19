import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/screens/game/game_screen.dart';
import 'package:tichu/screens/game/round_summary_screen.dart';
import 'package:tichu/screens/game/widgets/round_end_hold_button.dart';

import '../../utils/test_game_fixtures.dart';
import '../../utils/test_game_match_service.dart';

void main() {
  group('finished table', _roundEndHold);
  group('next round', _nextRoundWait);
}

Future<FakeGameMatchService> _endRound(WidgetTester tester) async {
  final backend = FakeGameMatchService();
  await tester.pumpWidget(
    MaterialApp(
      home: GameScreen(
        matchService: backend,
        sessionHandle: backend.sessionHandle,
      ),
    ),
  );
  backend.emit(buildPlayerSnapshot(scoreState: ScoreState.initial()));
  await tester.pump();
  backend.emit(
    buildPlayerSnapshot(
      scoreState: ScoreState.initial().copyWith(
        roundComplete: true,
        playerRoundPoints: {
          testHumanId: 35,
          testOpponentLeftId: 20,
          testOpponentPartnerId: 15,
          testOpponentRightId: 30,
        },
        finishOrder: [
          testHumanId,
          testOpponentLeftId,
          testOpponentPartnerId,
          testOpponentRightId,
        ],
      ),
    ),
    revision: 2,
  );
  await tester.pump();
  await tester.pump();
  return backend;
}

void _roundEndHold() {
  testWidgets('the finished table stays up until "Continue to score"', (
    tester,
  ) async {
    await _endRound(tester);
    expect(find.byType(RoundEndHoldButton), findsOne);

    // No timer: the table waits for the player.
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(find.byType(RoundSummaryScreen), findsNothing);

    await tester.tap(find.text('Continue to score'));
    await tester.pumpAndSettle();
    expect(find.byType(RoundEndHoldButton), findsNothing);
    expect(find.byType(RoundSummaryScreen), findsOne);
  });

  testWidgets("the finished table still shows each player's points", (
    tester,
  ) async {
    await _endRound(tester);
    expect(find.byType(RoundEndHoldButton), findsOne);
    for (final points in [35, 20, 15, 30]) {
      expect(find.textContaining('$points pts'), findsWidgets);
    }
  });
}

void _nextRoundWait() {
  testWidgets('the round summary waits until the next round is dealt', (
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
    backend.emit(buildPlayerSnapshot(scoreState: ScoreState.initial()));
    await tester.pump();

    // Round 1 ends; every player has to press "Start next round".
    backend.emit(
      buildPlayerSnapshot(
        scoreState: ScoreState.initial().copyWith(
          roundComplete: true,
          finishOrder: [
            testHumanId,
            testOpponentLeftId,
            testOpponentPartnerId,
            testOpponentRightId,
          ],
        ),
      ),
      revision: 2,
      roundAcknowledgementRequired: true,
      awaitingRoundAcknowledgement: [testHumanId, testOpponentPartnerId],
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue to score'));
    await tester.pumpAndSettle();
    expect(find.byType(RoundSummaryScreen), findsOne);

    await tester.tap(find.text('Start next round'));
    await tester.pump();
    expect(backend.acknowledgements, hasLength(1));
    // The host takes this player off the list.
    backend.emit(
      buildPlayerSnapshot(
        scoreState: ScoreState.initial().copyWith(
          roundComplete: true,
          finishOrder: [
            testHumanId,
            testOpponentLeftId,
            testOpponentPartnerId,
            testOpponentRightId,
          ],
        ),
      ),
      revision: 3,
      roundAcknowledgementRequired: true,
      awaitingRoundAcknowledgement: [testOpponentPartnerId],
    );

    // The others have not pressed it yet: the summary stays up, waiting
    // (its spinner never settles).
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(RoundSummaryScreen), findsOne);
    final partnerName = buildPlayerSnapshot().players
        .firstWhere((player) => player.id == testOpponentPartnerId)
        .name;
    expect(find.text('Waiting for $partnerName…'), findsOne);

    // Everyone pressed it: round 2 is dealt and the summary closes.
    backend.emit(
      buildPlayerSnapshot(
        scoreState: ScoreState.initial().copyWith(roundNumber: 2),
      ),
      revision: 4,
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(RoundSummaryScreen), findsNothing);
    expect(find.byType(GameScreen), findsOne);
  });
}
