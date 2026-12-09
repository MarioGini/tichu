import 'package:meta/meta.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/scoring/score_tracker.dart';

/// One finished round of a [GameHistoryEntry], seen from the local player.
@immutable
class RoundHistory {
  const RoundHistory({
    required this.round,
    required this.ourPoints,
    required this.theirPoints,
    required this.myCall,
    required this.wentOutFirst,
    required this.ourDoubleWin,
    required this.theirDoubleWin,
  });

  factory RoundHistory.fromJson(Map<String, Object?> json) => RoundHistory(
    round: json['round']! as int,
    ourPoints: json['our']! as int,
    theirPoints: json['their']! as int,
    myCall: TichuCall.values.byName(json['call'] as String? ?? 'none'),
    wentOutFirst: json['first'] as bool? ?? false,
    ourDoubleWin: json['ourDouble'] as bool? ?? false,
    theirDoubleWin: json['theirDouble'] as bool? ?? false,
  );

  final int round;
  final int ourPoints;
  final int theirPoints;

  /// The local player's call this round.
  final TichuCall myCall;

  /// The local player went out first (a call is then made).
  final bool wentOutFirst;
  final bool ourDoubleWin;
  final bool theirDoubleWin;

  bool get callMade => myCall != TichuCall.none && wentOutFirst;

  Map<String, Object?> toJson() => {
    'round': round,
    'our': ourPoints,
    'their': theirPoints,
    if (myCall != TichuCall.none) 'call': myCall.name,
    if (wentOutFirst) 'first': true,
    if (ourDoubleWin) 'ourDouble': true,
    if (theirDoubleWin) 'theirDouble': true,
  };
}

/// A game the local player sat in, kept on this device for the profile.
@immutable
class GameHistoryEntry {
  const GameHistoryEntry({
    required this.gameId,
    required this.startedAt,
    required this.updatedAt,
    required this.vsAi,
    required this.partnerName,
    required this.opponentNames,
    required this.targetScore,
    required this.ourScore,
    required this.theirScore,
    required this.complete,
    required this.won,
    required this.rounds,
  });

  factory GameHistoryEntry.fromJson(Map<String, Object?> json) =>
      GameHistoryEntry(
        gameId: json['id']! as String,
        startedAt: DateTime.parse(json['startedAt']! as String),
        updatedAt: DateTime.parse(json['updatedAt']! as String),
        vsAi: json['vsAi'] as bool? ?? false,
        partnerName: json['partner'] as String? ?? '',
        opponentNames: [
          for (final name in json['opponents'] as List? ?? const <Object?>[])
            name! as String,
        ],
        targetScore: json['target'] as int? ?? 1000,
        ourScore: json['our']! as int,
        theirScore: json['their']! as int,
        complete: json['complete'] as bool? ?? false,
        won: json['won'] as bool?,
        rounds: [
          for (final r in json['rounds'] as List? ?? const <Object?>[])
            RoundHistory.fromJson(Map<String, Object?>.from(r! as Map)),
        ],
      );

  /// The entry of game [gameId] at a round end ([score]), seen by player
  /// [selfId]: [previous] (the same game's entry so far) gains the finished
  /// round. Null when [selfId] has no seat in the game.
  static GameHistoryEntry? atRoundEnd({
    required String gameId,
    required List<GamePlayer> players,
    required ScoreState score,
    required String selfId,
    GameHistoryEntry? previous,
    DateTime? now,
  }) {
    final me = _playerById(players, selfId);
    if (me == null) return null;
    final ourTeam = me.seat % 2;
    bool ours(String id) =>
        _playerById(players, id)?.seat.isEven == (ourTeam == 0);
    final at = (now ?? DateTime.now()).toUtc();
    final rounds = [...?previous?.rounds];
    final roundScore = score.rounds.isEmpty ? null : score.rounds.last;
    if (score.roundComplete &&
        roundScore != null &&
        roundScore.roundNumber == score.roundNumber &&
        rounds.every((r) => r.round != score.roundNumber)) {
      final teamOne = ourTeam == 0;
      final finish = roundScore.finishOrder;
      rounds.add(
        RoundHistory(
          round: score.roundNumber,
          ourPoints: teamOne
              ? roundScore.teamOnePoints
              : roundScore.teamTwoPoints,
          theirPoints: teamOne
              ? roundScore.teamTwoPoints
              : roundScore.teamOnePoints,
          myCall: score.tichuCalls[selfId] ?? TichuCall.none,
          wentOutFirst: finish.isNotEmpty && finish.first == selfId,
          ourDoubleWin:
              roundScore.isMatch && finish.isNotEmpty && ours(finish.first),
          theirDoubleWin:
              roundScore.isMatch && finish.isNotEmpty && !ours(finish.first),
        ),
      );
    }
    final others = [
      for (final p in players)
        if (p.id != selfId) p,
    ];
    final winningTeam = score.gameComplete ? score.winningTeam : null;
    return GameHistoryEntry(
      gameId: gameId,
      startedAt: previous?.startedAt ?? at,
      updatedAt: at,
      vsAi: others.every((p) => p.type == PlayerType.automated),
      partnerName:
          [
            for (final p in others)
              if (p.seat % 2 == ourTeam) p.name,
          ].firstOrNull ??
          '',
      opponentNames: [
        for (final p in others)
          if (p.seat % 2 != ourTeam) p.name,
      ],
      targetScore: score.targetScore,
      ourScore: ourTeam == 0 ? score.teamOneTotal : score.teamTwoTotal,
      theirScore: ourTeam == 0 ? score.teamTwoTotal : score.teamOneTotal,
      complete: score.gameComplete,
      won: winningTeam == null ? null : winningTeam == ourTeam,
      rounds: rounds,
    );
  }

  final String gameId;
  final DateTime startedAt;
  final DateTime updatedAt;

  /// Every other seat was a bot.
  final bool vsAi;
  final String partnerName;
  final List<String> opponentNames;
  final int targetScore;
  final int ourScore;
  final int theirScore;

  /// The match reached its target score (else it was left early).
  final bool complete;

  /// Null while not complete, and for a tie.
  final bool? won;
  final List<RoundHistory> rounds;

  Map<String, Object?> toJson() => {
    'id': gameId,
    'startedAt': startedAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
    'vsAi': vsAi,
    'partner': partnerName,
    'opponents': opponentNames,
    'target': targetScore,
    'our': ourScore,
    'their': theirScore,
    'complete': complete,
    'won': ?won,
    'rounds': [for (final r in rounds) r.toJson()],
  };

  static GamePlayer? _playerById(List<GamePlayer> players, String id) {
    for (final p in players) {
      if (p.id == id) return p;
    }
    return null;
  }
}

/// Totals over a player's [GameHistoryEntry]s, for the profile screen.
@immutable
class ProfileStats {
  factory ProfileStats.of(Iterable<GameHistoryEntry> games) {
    var finished = 0;
    var won = 0;
    var lost = 0;
    var unfinished = 0;
    var rounds = 0;
    var pointsFor = 0;
    var pointsAgainst = 0;
    var tichuCalled = 0;
    var tichuMade = 0;
    var grandCalled = 0;
    var grandMade = 0;
    var outFirst = 0;
    var doubleWins = 0;
    var doubleLosses = 0;
    for (final game in games) {
      if (game.complete) {
        finished++;
        if (game.won == true) won++;
        if (game.won == false) lost++;
      } else {
        unfinished++;
      }
      for (final r in game.rounds) {
        rounds++;
        pointsFor += r.ourPoints;
        pointsAgainst += r.theirPoints;
        if (r.wentOutFirst) outFirst++;
        if (r.ourDoubleWin) doubleWins++;
        if (r.theirDoubleWin) doubleLosses++;
        switch (r.myCall) {
          case TichuCall.tichu:
            tichuCalled++;
            if (r.callMade) tichuMade++;
          case TichuCall.grandTichu:
            grandCalled++;
            if (r.callMade) grandMade++;
          case TichuCall.none:
        }
      }
    }
    return ProfileStats._(
      gamesFinished: finished,
      gamesWon: won,
      gamesLost: lost,
      gamesUnfinished: unfinished,
      roundsPlayed: rounds,
      pointsFor: pointsFor,
      pointsAgainst: pointsAgainst,
      tichuCalled: tichuCalled,
      tichuMade: tichuMade,
      grandTichuCalled: grandCalled,
      grandTichuMade: grandMade,
      wentOutFirst: outFirst,
      doubleWins: doubleWins,
      doubleLosses: doubleLosses,
    );
  }

  const ProfileStats._({
    required this.gamesFinished,
    required this.gamesWon,
    required this.gamesLost,
    required this.gamesUnfinished,
    required this.roundsPlayed,
    required this.pointsFor,
    required this.pointsAgainst,
    required this.tichuCalled,
    required this.tichuMade,
    required this.grandTichuCalled,
    required this.grandTichuMade,
    required this.wentOutFirst,
    required this.doubleWins,
    required this.doubleLosses,
  });

  final int gamesFinished;
  final int gamesWon;
  final int gamesLost;
  final int gamesUnfinished;
  final int roundsPlayed;
  final int pointsFor;
  final int pointsAgainst;
  final int tichuCalled;
  final int tichuMade;
  final int grandTichuCalled;
  final int grandTichuMade;
  final int wentOutFirst;
  final int doubleWins;
  final int doubleLosses;

  /// Share of finished games won, null before the first one.
  double? get winRate => gamesFinished == 0 ? null : gamesWon / gamesFinished;

  /// Our team's points minus theirs per round, null before the first round.
  double? get pointDiffPerRound =>
      roundsPlayed == 0 ? null : (pointsFor - pointsAgainst) / roundsPlayed;
}
