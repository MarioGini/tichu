import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/screens/game/round_summary_screen.dart';
import 'package:tichu/services/peer/peer_network.dart';

const _afterRoundOne = ScoreState(
  roundNumber: 1,
  teamOneTotal: 0,
  teamTwoTotal: 300,
  teamOneRound: 0,
  teamTwoRound: 300,
  playerRoundPoints: {},
  tichuCalls: {},
  roundComplete: true,
  targetScore: 1000,
  gameComplete: false,
  winningTeam: null,
  finishOrder: [],
  rounds: [],
);

void main() {
  /// The summary on top of a page, as the game screen shows it.
  Future<void> showSummary(
    WidgetTester tester, {
    required Future<void> Function() onStartNextRound,
    required VoidCallback onBackHome,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => RoundSummaryScreen(
                  scoreState: _afterRoundOne,
                  onBackHome: onBackHome,
                  onStartNextRound: onStartNextRound,
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('a next round that cannot start is reported', (tester) async {
    await showSummary(
      tester,
      onStartNextRound: () async => throw const HostUnreachableException(),
      onBackHome: () {},
    );

    await tester.tap(find.text('Start next round'));
    await tester.pumpAndSettle();

    expect(find.text('The host of this game is not answering.'), findsOne);
    expect(find.byType(RoundSummaryScreen), findsOne);
  });

  testWidgets('the game can be left from the summary', (tester) async {
    var left = false;
    await showSummary(
      tester,
      onStartNextRound: () async {},
      onBackHome: () => left = true,
    );

    await tester.tap(find.text('Leave game'));
    expect(left, isTrue);
  });
}
