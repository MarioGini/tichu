part of '../game_screen.dart';

/// Round / match end: celebrations, then the round summary screen.
mixin _GameScreenRoundEnd on _GameScreenStateBase {
  @override
  void _maybeShowRoundCompleteDialog(PlayerSnapshot snapshot) {
    final scoreState = snapshot.scoreState;
    if (!scoreState.roundComplete) return;
    if (scoreState.roundNumber <= _lastDialogRoundNumber) return;

    _lastDialogRoundNumber = scoreState.roundNumber;
    _roundCompleteAcknowledged = false;
    unawaited(_recordRoundInHistory(snapshot));
    final doubleWin = _buildDoubleWinMessage(snapshot);
    final gameResult = _buildGameResultMessage(
      scoreState,
      localTeam: _localTeam(snapshot),
    );

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;

      if (doubleWin != null) {
        await _showCelebrationBeforeSummary(
          message: doubleWin.message,
          label: null,
          isPositive: doubleWin.isPositive,
          showPenguinFirework: true,
        );
        if (!mounted) return;
      }

      // The game result last: it follows from this round's events.
      if (gameResult != null) {
        await _showCelebrationBeforeSummary(
          message: gameResult.message,
          label: 'MATCH',
          isPositive: gameResult.isPositive,
        );
        if (!mounted) return;
      }

      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (context) => RoundSummaryScreen(
            scoreState: scoreState,
            localTeam: _localTeam(snapshot),
            onBackHome: () {
              Navigator.of(context).pop();
              Navigator.of(context).pop();
            },
            onStartNextRound: scoreState.gameComplete
                ? null
                : () async {
                    setState(() {
                      _roundCompleteAcknowledged = true;
                    });
                    await _startRound();
                  },
          ),
        ),
      );
    });
  }

  /// Adds the finished round (and the result, at the match end) to this
  /// device's game history, shown on the profile.
  Future<void> _recordRoundInHistory(PlayerSnapshot snapshot) async {
    try {
      final entry = GameHistoryEntry.atRoundEnd(
        gameId: snapshot.gameId,
        players: snapshot.players,
        score: snapshot.scoreState,
        selfId: _humanId,
        previous: await _historyStore.find(snapshot.gameId),
      );
      if (entry != null) await _historyStore.save(entry);
    } on Exception catch (error) {
      // No local storage (e.g. a private browser window): the game goes
      // on, only the profile misses it.
      debugPrint('Game history not saved: $error');
    }
  }

  Future<void> _showCelebrationBeforeSummary({
    required String message,
    required String? label,
    required bool isPositive,
    bool showPenguinFirework = false,
  }) async {
    if (!mounted) return;
    await Navigator.of(context).push(
      PageRouteBuilder<void>(
        opaque: false,
        barrierColor: Colors.transparent,
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (context, animation, secondaryAnimation) =>
            TichuCelebrationOverlay(
              message: message,
              label: label,
              isPositive: isPositive,
              showPenguinFirework: showPenguinFirework,
            ),
      ),
    );
  }

  ({String message, bool isPositive})? _buildGameResultMessage(
    ScoreState scoreState, {
    required int localTeam,
  }) {
    if (!scoreState.gameComplete) return null;
    final winningTeam = scoreState.winningTeam;
    if (winningTeam == null) {
      return (message: 'The match ends in a tie!', isPositive: false);
    }
    return winningTeam == localTeam
        ? (message: 'Your team wins the match!', isPositive: true)
        : (message: 'Other team wins the match!', isPositive: false);
  }

  /// A match (double win): the first player out's partner went out second.
  ({String message, bool isPositive})? _buildDoubleWinMessage(
    PlayerSnapshot snapshot,
  ) {
    final scoreState = snapshot.scoreState;
    if (scoreState.rounds.isEmpty) return null;
    final round = scoreState.rounds.last;
    if (round.roundNumber != scoreState.roundNumber || !round.isMatch) {
      return null;
    }
    String nameOf(String playerId) =>
        snapshot.players.firstWhere((player) => player.id == playerId).name;
    final first = round.finishOrder[0];
    final names = '${nameOf(first)} and ${nameOf(round.finishOrder[1])}';
    return _isOurTeamPlayer(snapshot, first)
        ? (message: '$names went out first and second!', isPositive: true)
        : (
            message: '$names went out first and second against your team.',
            isPositive: false,
          );
  }

  int _localTeam(PlayerSnapshot snapshot) {
    for (final player in snapshot.players) {
      if (player.id == _humanId) return player.seat % 2;
    }
    return 0;
  }

  /// Called when the first player went out: celebrate (or announce) a
  /// successful Tichu right away instead of waiting for the round end.
  @override
  void _maybeShowTichuOut(PlayerSnapshot snapshot) {
    final finishOrder = snapshot.scoreState.finishOrder;
    if (finishOrder.isEmpty) return;
    final outId = finishOrder.first;
    final call = snapshot.scoreState.tichuCalls[outId];
    if (call == null || call == TichuCall.none) return;

    final name = snapshot.players
        .firstWhere((player) => player.id == outId)
        .name;
    final label = call == TichuCall.grandTichu ? 'GRAND TICHU' : 'TICHU';
    final isPositive = _isOurTeamPlayer(snapshot, outId);
    final message = outId == _humanId
        ? 'You made it!'
        : isPositive
        ? '$name made it!'
        : '$name made it against your team.';
    setState(() {
      _tichuOutEventId++;
      _tichuOutEvent = (label: label, message: message, isPositive: isPositive);
    });
  }

  bool _isOurTeamPlayer(PlayerSnapshot snapshot, String playerId) {
    final mySeat = snapshot.players
        .firstWhere((player) => player.id == _humanId)
        .seat;
    final winnerSeat = snapshot.players
        .firstWhere((player) => player.id == playerId)
        .seat;
    return mySeat % 2 == winnerSeat % 2;
  }
}
