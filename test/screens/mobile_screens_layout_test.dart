import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/screens/game/round_summary_screen.dart';
import 'package:tichu/screens/home/home_screen.dart';

import '../utils/test_game_fixtures.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final size in const [
    Size(412, 839),
    Size(863, 360),
    Size(915, 412),
    Size(600, 360),
    Size(1280, 800),
  ]) {
    testWidgets('home screen fits at ${size.width.toInt()}x'
        '${size.height.toInt()}', (tester) async {
      tester.view
        ..physicalSize = size * 2
        ..devicePixelRatio = 2;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
      await tester.pump();

      expect(tester.takeException(), isNull);
      final play = find.text('Play vs AI');
      expect(play, findsOneWidget);
      final rect = tester.getRect(play);
      expect(rect.bottom, lessThanOrEqualTo(size.height));
      expect(rect.right, lessThanOrEqualTo(size.width));

      // Stop the periodic lobby refresh.
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final size in const [Size(863, 360), Size(412, 839)]) {
    testWidgets('round summary with 12 rounds fits at '
        '${size.width.toInt()}x${size.height.toInt()}', (tester) async {
      tester.view
        ..physicalSize = size * 2
        ..devicePixelRatio = 2;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          home: RoundSummaryScreen(
            players: testPlayers,
            scoreState: ScoreState(
              roundNumber: 13,
              teamOneTotal: 900,
              teamTwoTotal: 700,
              teamOneRound: 100,
              teamTwoRound: 0,
              playerRoundPoints: const {},
              roundComplete: true,
              targetScore: 1000,
              gameComplete: false,
              winningTeam: null,
              finishOrder: const [],
              rounds: [
                for (var i = 0; i < 12; i++)
                  RoundScore(
                    roundNumber: i + 1,
                    teamOnePoints: 75,
                    teamTwoPoints: 25,
                    teamOneCardPoints: 75,
                    teamTwoCardPoints: 25,
                    teamOneBonusPoints: 0,
                    teamTwoBonusPoints: 0,
                    finishOrder: const [],
                    roundEndType: RoundEndType.normal,
                  ),
              ],
              tichuCalls: const {},
            ),
            onBackHome: () {},
            onStartNextRound: () async {},
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(
        find.text('Start next round'),
        100,
        scrollable: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        ),
      );
      expect(find.text('Start next round'), findsOneWidget);
    });
  }

  testWidgets('round summary labels teams from the local player view', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: RoundSummaryScreen(
          players: testPlayers,
          localTeam: 1,
          scoreState: const ScoreState(
            roundNumber: 5,
            teamOneTotal: 400,
            teamTwoTotal: 1100,
            teamOneRound: 0,
            teamTwoRound: 200,
            playerRoundPoints: {},
            roundComplete: true,
            targetScore: 1000,
            gameComplete: true,
            winningTeam: 1,
            finishOrder: [],
            rounds: [
              RoundScore(
                roundNumber: 1,
                teamOnePoints: 400,
                teamTwoPoints: 1100,
                teamOneCardPoints: 0,
                teamTwoCardPoints: 0,
                teamOneBonusPoints: 0,
                teamTwoBonusPoints: 0,
                finishOrder: [],
                roundEndType: RoundEndType.normal,
              ),
            ],
            tichuCalls: {},
          ),
          onBackHome: () {},
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Opponent 1 and Opponent 3 win!'), findsOneWidget);
    expect(find.text('Finish'), findsOneWidget);
    // "Your team" column comes first and shows team two's total.
    final yourTotal = tester.getCenter(find.text('1100').last);
    final otherTotal = tester.getCenter(find.text('400').last);
    expect(yourTotal.dx, lessThan(otherTotal.dx));
  });
}
