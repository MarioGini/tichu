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
    final gameResult = _buildGameResultMessage(
      scoreState,
      localTeam: _localTeam(snapshot),
    );

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // The Tichu / match overlay plays out over the table first.
      await _tichuOutDone?.future;
      if (!mounted) return;

      // The finished table stays up until the player continues: the last
      // plays (often quick ones by bots, once this player is out) stay
      // readable.
      if (!_newRoundStarted(_snapshot)) {
        final hold = Completer<void>();
        setState(() => _roundEndHold = hold);
        await hold.future;
        if (!mounted) return;
      }

      // The game result last: it follows from this round's events.
      if (gameResult != null) {
        await _showCelebrationBeforeSummary(
          message: gameResult.message,
          isPositive: gameResult.isPositive,
        );
        if (!mounted) return;
      }

      // Every player pressed "Start next round" while the overlays played
      // (e.g. the others, with this seat played by a bot): no summary.
      if (_newRoundStarted(_snapshot)) return;

      final route = MaterialPageRoute<void>(
        builder: (context) => RoundSummaryScreen(
          scoreState: scoreState,
          localTeam: _localTeam(snapshot),
          awaitingPlayers: _awaitingNextRound,
          lastHand: lastHandOf(snapshot, _humanId),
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
      );
      _roundSummaryRoute = route;
      await Navigator.of(context).push(route);
      if (identical(_roundSummaryRoute, route)) _roundSummaryRoute = null;
    });
  }

  /// Closes the round summary once the next round is dealt: until every
  /// player pressed "Start next round" it stays up, waiting, instead of
  /// showing the finished round's table.
  @override
  void _closeRoundSummaryOnNewRound(PlayerSnapshot snapshot) {
    if (!_newRoundStarted(snapshot)) return;
    _endRoundEndHold();
    final route = _roundSummaryRoute;
    if (route == null) return;
    _roundSummaryRoute = null;
    if (route.isActive) Navigator.of(context).removeRoute(route);
  }

  /// Lets the round summary come: the player pressed "Continue to score"
  /// (or the next round is dealt).
  @override
  void _endRoundEndHold() {
    final hold = _roundEndHold;
    if (hold == null) return;
    setState(() => _roundEndHold = null);
    hold.complete();
  }

  /// Whether [snapshot] is of a round after the last one summarized.
  bool _newRoundStarted(PlayerSnapshot? snapshot) =>
      snapshot != null &&
      !snapshot.scoreState.roundComplete &&
      snapshot.scoreState.roundNumber > _lastDialogRoundNumber;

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
    required bool isPositive,
  }) async {
    if (!mounted) return;
    await Navigator.of(context).push(
      PageRouteBuilder<void>(
        opaque: false,
        barrierColor: Colors.transparent,
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (context, animation, secondaryAnimation) =>
            TichuCelebrationOverlay(message: message, isPositive: isPositive),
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
      return (message: 'The game ends in a tie!', isPositive: false);
    }
    return winningTeam == localTeam
        ? (message: 'Your team wins the game!', isPositive: true)
        : (message: 'Other team wins the game!', isPositive: false);
  }

  int _localTeam(PlayerSnapshot snapshot) {
    for (final player in snapshot.players) {
      if (player.id == _humanId) return player.seat % 2;
    }
    return 0;
  }

  /// Called when players went out: celebrate (or announce) a successful
  /// Tichu when the caller goes out first, and a match when the partner goes
  /// out second, right away instead of waiting for the round end. Both
  /// together are one overlay: "TICHU MATCH".
  @override
  void _maybeShowTichuOut(
    List<String> previousFinishOrder,
    PlayerSnapshot snapshot,
  ) {
    final finishOrder = snapshot.scoreState.finishOrder;
    if (finishOrder.isEmpty) return;
    final firstOut = previousFinishOrder.isEmpty;
    final match =
        previousFinishOrder.length < 2 &&
        finishOrder.length >= 2 &&
        _sameTeam(snapshot, finishOrder[0], finishOrder[1]);
    if (!firstOut && !match) return;

    final outId = finishOrder.first;
    final call = snapshot.scoreState.tichuCalls[outId] ?? TichuCall.none;
    final celebration = switch ((call, match)) {
      (TichuCall.tichu, false) => Celebration.tichu,
      (TichuCall.grandTichu, false) => Celebration.grandTichu,
      (TichuCall.none, false) => null,
      (TichuCall.none, true) => Celebration.match,
      (TichuCall.tichu, true) => Celebration.tichuMatch,
      (TichuCall.grandTichu, true) => Celebration.grandTichuMatch,
    };
    if (celebration == null) return;
    final isPositive = _isOurTeamPlayer(snapshot, outId);
    setState(() {
      // A running Tichu overlay turns into the Tichu match one.
      if (_tichuOutEvent == null) _tichuOutEventId++;
      _tichuOutEvent = (celebration: celebration, isPositive: isPositive);
    });
    _tichuOutDone ??= Completer<void>();
  }

  @override
  void _endCelebration() {
    setState(() => _tichuOutEvent = null);
    _tichuOutDone?.complete();
    _tichuOutDone = null;
    // Play goes on: the bot whose turn waited, or the player's auto-pass.
    final snapshot = _snapshot;
    if (snapshot == null) return;
    _lastAutoConfirmKey = null;
    _maybeAutoConfirmOpponentTurn(snapshot);
    _maybeAutoPass(snapshot);
  }

  bool _sameTeam(PlayerSnapshot snapshot, String a, String b) {
    int seatOf(String id) =>
        snapshot.players.firstWhere((player) => player.id == id).seat;
    return seatOf(a) % 2 == seatOf(b) % 2;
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
