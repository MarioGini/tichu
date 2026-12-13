import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/screens/game/game_screen.dart';
import 'package:tichu/screens/game/round_summary_screen.dart';
import 'package:tichu/screens/game/widgets/round_end_hold_button.dart';

import '../../utils/test_game_fixtures.dart';
import '../../utils/test_game_match_service.dart';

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

void main() {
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
}
