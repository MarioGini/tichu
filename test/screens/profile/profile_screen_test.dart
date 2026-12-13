import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tichu/app_version.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/profile/game_history.dart';
import 'package:tichu/profile/game_history_store.dart';
import 'package:tichu/screens/profile/profile_screen.dart';
import 'package:tichu/services/account/player_account.dart';

void main() {
  final account = PlayerAccount(
    id: '3f9a0000-0000-4000-8000-000000000000',
    displayName: 'Mario',
    createdAt: DateTime.utc(2026),
  );

  testWidgets('an anonymous player without games sees an empty profile', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ProfileScreen(
          account: account,
          historyStore: InMemoryGameHistoryStore(),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Mario'), findsOneWidget);
    expect(find.textContaining('Guest account #3F9A'), findsOneWidget);
    expect(find.textContaining('No games yet'), findsOneWidget);
    // `dev` without TICHU_COMMIT.
    expect(find.text('App build $appBuildLabel'), findsOneWidget);
  });

  testWidgets('the profile shows stats and recent games', (tester) async {
    const players = [
      GamePlayer(id: 'me', name: 'Mario', seat: 0, type: PlayerType.human),
      GamePlayer(id: 'p', name: 'Anna', seat: 2, type: PlayerType.human),
      GamePlayer(id: 'o1', name: 'Bob', seat: 1, type: PlayerType.human),
      GamePlayer(id: 'o2', name: 'Cleo', seat: 3, type: PlayerType.human),
    ];
    const round = RoundScore(
      roundNumber: 1,
      teamOnePoints: 1000,
      teamTwoPoints: 0,
      teamOneCardPoints: 0,
      teamTwoCardPoints: 0,
      teamOneBonusPoints: 0,
      teamTwoBonusPoints: 0,
      finishOrder: ['me', 'p', 'o1', 'o2'],
      roundEndType: RoundEndType.match,
    );
    final store = InMemoryGameHistoryStore();
    await store.save(
      GameHistoryEntry.atRoundEnd(
        gameId: 'g',
        players: players,
        score: ScoreState.initial().copyWith(
          roundComplete: true,
          teamOneTotal: 1000,
          rounds: [round],
          gameComplete: true,
          winningTeam: 0,
        ),
        selfId: 'me',
      )!,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ProfileScreen(account: account, historyStore: store),
      ),
    );
    await tester.pump();
    expect(find.text('1 / 1'), findsOneWidget);
    expect(find.text('100 %'), findsWidgets);
    expect(find.text('Won'), findsOneWidget);
    expect(find.text('1000 : 0'), findsOneWidget);
    expect(find.textContaining('with Anna vs Bob & Cleo'), findsOneWidget);
  });

  testWidgets('many games scroll in their own list below fixed stats', (
    tester,
  ) async {
    const players = [
      GamePlayer(id: 'me', name: 'Mario', seat: 0, type: PlayerType.human),
      GamePlayer(id: 'p', name: 'Anna', seat: 2, type: PlayerType.human),
      GamePlayer(id: 'o1', name: 'Bob', seat: 1, type: PlayerType.human),
      GamePlayer(id: 'o2', name: 'Cleo', seat: 3, type: PlayerType.human),
    ];
    final store = InMemoryGameHistoryStore();
    for (var i = 0; i < 40; i++) {
      await store.save(
        GameHistoryEntry.atRoundEnd(
          gameId: 'g$i',
          players: players,
          score: ScoreState.initial().copyWith(
            roundComplete: true,
            teamOneTotal: i,
          ),
          selfId: 'me',
        )!,
      );
    }
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: ProfileScreen(account: account, historyStore: store),
      ),
    );
    await tester.pump();
    final header = tester.getTopLeft(find.text('Mario'));
    await tester.drag(find.byType(Card).first, const Offset(0, -2000));
    await tester.pump();
    // The games scrolled; the header stayed put.
    expect(tester.getTopLeft(find.text('Mario')), header);
    expect(find.text('Recent games'), findsOneWidget);
    expect(find.text('App build $appBuildLabel'), findsOneWidget);
  });
}
