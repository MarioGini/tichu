import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/profile/game_history.dart';
import 'package:tichu/profile/game_history_store.dart';

const _players = [
  GamePlayer(id: 'me', name: 'Mario', seat: 1, type: PlayerType.human),
  GamePlayer(id: 'b0', name: 'Bot A', seat: 0, type: PlayerType.automated),
  GamePlayer(id: 'b2', name: 'Bot B', seat: 2, type: PlayerType.automated),
  GamePlayer(id: 'b3', name: 'Bot C', seat: 3, type: PlayerType.automated),
];

ScoreState _roundEnd({
  required int round,
  required int teamOne,
  required int teamTwo,
  required List<String> finish,
  Map<String, TichuCall> calls = const {},
  bool match = false,
  bool gameComplete = false,
  int? winningTeam,
  List<RoundScore> earlier = const [],
}) {
  final roundScore = RoundScore(
    roundNumber: round,
    teamOnePoints: teamOne,
    teamTwoPoints: teamTwo,
    teamOneCardPoints: 0,
    teamTwoCardPoints: 0,
    teamOneBonusPoints: 0,
    teamTwoBonusPoints: 0,
    finishOrder: finish,
    roundEndType: match ? RoundEndType.match : RoundEndType.normal,
  );
  final rounds = [...earlier, roundScore];
  return ScoreState.initial().copyWith(
    roundNumber: round,
    roundComplete: true,
    teamOneTotal: rounds.fold<int>(0, (n, r) => n + r.teamOnePoints),
    teamTwoTotal: rounds.fold<int>(0, (n, r) => n + r.teamTwoPoints),
    rounds: rounds,
    finishOrder: finish,
    tichuCalls: calls,
    gameComplete: gameComplete,
    winningTeam: winningTeam,
  );
}

void main() {
  test('rounds are seen from the local player and its team', () {
    final first = _roundEnd(
      round: 1,
      teamOne: 20,
      teamTwo: 280,
      finish: ['me', 'b3', 'b0', 'b2'],
      calls: {'me': TichuCall.tichu},
      match: true,
    );
    final afterOne = GameHistoryEntry.atRoundEnd(
      gameId: 'g1',
      players: _players,
      score: first,
      selfId: 'me',
      now: DateTime.utc(2026, 12, 3),
    )!;
    expect(afterOne.vsAi, isTrue);
    expect(afterOne.partnerName, 'Bot C');
    expect(afterOne.opponentNames, ['Bot A', 'Bot B']);
    expect((afterOne.ourScore, afterOne.theirScore), (280, 20));
    expect(afterOne.complete, isFalse);
    expect(afterOne.won, isNull);
    final r1 = afterOne.rounds.single;
    expect((r1.ourPoints, r1.theirPoints), (280, 20));
    expect(r1.callMade, isTrue);
    expect(r1.ourDoubleWin, isTrue);

    final second = _roundEnd(
      round: 2,
      teamOne: 300,
      teamTwo: -100,
      finish: ['b0', 'b2', 'me', 'b3'],
      calls: {'me': TichuCall.grandTichu},
      match: true,
      gameComplete: true,
      winningTeam: 0,
      earlier: first.rounds,
    );
    final done = GameHistoryEntry.atRoundEnd(
      gameId: 'g1',
      players: _players,
      score: second,
      selfId: 'me',
      previous: afterOne,
      now: DateTime.utc(2026, 12, 2),
    )!;
    expect(done.startedAt, DateTime.utc(2026, 12, 3));
    expect(done.complete, isTrue);
    expect(done.won, isFalse);
    expect(done.rounds, hasLength(2));

    // The same round end seen twice is counted once.
    final again = GameHistoryEntry.atRoundEnd(
      gameId: 'g1',
      players: _players,
      score: second,
      selfId: 'me',
      previous: done,
    )!;
    expect(again.rounds, hasLength(2));

    final stats = ProfileStats.of([GameHistoryEntry.fromJson(done.toJson())]);
    expect(stats.gamesFinished, 1);
    expect(stats.gamesLost, 1);
    expect(stats.gamesWon, 0);
    expect(stats.roundsPlayed, 2);
    expect((stats.tichuCalled, stats.tichuMade), (1, 1));
    expect((stats.grandTichuCalled, stats.grandTichuMade), (1, 0));
    expect((stats.doubleWins, stats.doubleLosses), (1, 1));
    expect(stats.wentOutFirst, 1);
    expect(stats.pointDiffPerRound, ((280 - 20) + (-100 - 300)) / 2);
  });

  test('a spectator has no history entry', () {
    expect(
      GameHistoryEntry.atRoundEnd(
        gameId: 'g',
        players: _players,
        score: _roundEnd(round: 1, teamOne: 0, teamTwo: 0, finish: []),
        selfId: 'nobody',
      ),
      isNull,
    );
  });

  test('the shared preferences store keeps the newest games', () async {
    SharedPreferences.setMockInitialValues({});
    final store = SharedPreferencesGameHistoryStore(maxGames: 2);
    GameHistoryEntry game(String id, int our) => GameHistoryEntry.atRoundEnd(
      gameId: id,
      players: _players,
      score: _roundEnd(round: 1, teamOne: 0, teamTwo: our, finish: ['me']),
      selfId: 'me',
    )!;
    await store.save(game('a', 10));
    await store.save(game('b', 20));
    await store.save(game('a', 30));
    await store.save(game('c', 40));
    final games = await SharedPreferencesGameHistoryStore().load();
    expect(
      [for (final g in games) (g.gameId, g.ourScore)],
      [('c', 40), ('a', 30)],
    );
    expect((await store.find('a'))?.ourScore, 30);
    await store.clear();
    expect(await store.load(), isEmpty);
  });
}
