import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/screens/game/round_summary_screen.dart';
import 'package:tichu/services/peer/peer_network.dart';

import '../../utils/test_game_fixtures.dart';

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
                  players: testPlayers,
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
    // It can be tried again.
    expect(find.text('Start next round'), findsOne);
  });

  testWidgets('after Start next round the summary waits for the others', (
    tester,
  ) async {
    var presses = 0;
    await showSummary(
      tester,
      onStartNextRound: () async => presses++,
      onBackHome: () {},
    );

    await tester.tap(find.text('Start next round'));
    await tester.pump();

    // Still the summary, not the finished round's table; the button waits
    // (the game screen closes the summary when the next round is dealt).
    expect(presses, 1);
    expect(find.byType(RoundSummaryScreen), findsOne);
    expect(find.text('Waiting for other players…'), findsOne);
    await tester.tap(find.text('Waiting for other players…'));
    await tester.pump();
    expect(presses, 1);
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
