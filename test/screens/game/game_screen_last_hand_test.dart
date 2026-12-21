import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/screens/game/game_screen.dart';
import 'package:tichu/screens/game/round_summary_screen.dart';
import 'package:tichu/screens/game/widgets/last_hand_view.dart';
import 'package:tichu/theme/app_theme.dart';
import 'package:tichu/widgets/card_widget.dart';

import '../../utils/test_game_fixtures.dart';
import '../../utils/test_game_match_service.dart';

const _sizes = <Size>[
  Size(360, 640),
  Size(393, 852),
  Size(780, 360),
  Size(1366, 768),
];

void main() {
  Future<void> endRound(
    WidgetTester tester, {
    required Size size,
    required String last,
    bool gameComplete = false,
  }) async {
    // Not setSurfaceSize: the layout also reads MediaQuery.
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final backend = FakeGameMatchService();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        home: GameScreen(
          matchService: backend,
          sessionHandle: backend.sessionHandle,
        ),
      ),
    );
    backend.emit(buildPlayerSnapshot(scoreState: ScoreState.initial()));
    await tester.pump();
    expect(find.byType(LastHandView), findsNothing);
    backend.emit(
      buildRoundEndSnapshot(last: last, gameComplete: gameComplete),
      revision: 2,
    );
    await tester.pump();
    await tester.pump();
  }

  Future<void> expectHandShown(WidgetTester tester) async {
    expect(tester.takeException(), isNull);
    final cards = find.byType(CardWidget);
    expect(cards, findsNWidgets(testLastHand.length));
    expect(tester.getSize(cards.first).height, greaterThan(50));
    expect(find.textContaining('−10 points to'), findsOne);
    expect(find.text('Continue to score'), findsOne);
  }

  for (final size in _sizes) {
    testWidgets('the table shows the last hand at $size', (tester) async {
      await endRound(tester, size: size, last: testHumanId);
      await expectHandShown(tester);
    });
  }

  testWidgets("the table shows an opponent's last hand", (tester) async {
    await endRound(tester, size: _sizes.first, last: testOpponentRightId);
    await expectHandShown(tester);
  });

  testWidgets('the table shows the last hand of the match', (tester) async {
    await endRound(
      tester,
      size: _sizes.first,
      last: testHumanId,
      gameComplete: true,
    );
    await expectHandShown(tester);
  });

  testWidgets('the hand is gone after "Continue to score"', (tester) async {
    await endRound(
      tester,
      size: const Size(393, 852),
      last: testOpponentRightId,
    );
    await tester.tap(find.text('Continue to score'));
    await tester.pumpAndSettle();
    expect(find.byType(RoundSummaryScreen), findsOne);
    expect(find.byType(LastHandView), findsNothing);
  });
}
