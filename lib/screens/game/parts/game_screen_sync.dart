part of '../game_screen.dart';

mixin _GameScreenSync on _GameScreenStateBase {
  Future<void> _initializeMatch() async {
    // precacheImage reads MediaQuery, which initState may not use yet.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(CardWidget.precacheCardAssets(context));
    });
    final matchId = _sessionHandle.matchId;
    if (matchId == null) {
      throw StateError('Session handle does not have an active matchId.');
    }

    _matchSubscription = _matchService
        .watchMatch(matchId, accessToken: _sessionHandle.accessToken)
        .listen(_handleMatchView, onError: _handleMatchError);
    if (!mounted) return;
    setState(() {
      _gameId = matchId;
    });
  }

  /// A remote host that stops answering is reported (the watch goes on and
  /// recovers when it answers again); a game that refuses this player or
  /// was closed is left.
  void _handleMatchError(Object error, StackTrace stackTrace) {
    if (error is! Exception) Error.throwWithStackTrace(error, stackTrace);
    _showSnack(error is RequestRejectedException ? error.message : '$error');
    if (error is RequestRejectedException && mounted) {
      Navigator.of(context).maybePop();
    }
  }

  void _handleMatchView(GameMatchView view) {
    _matchRevision = view.revision;
    _selfSeat = view.selfSeat;
    if (!view.roundAcknowledgementRequired) {
      _roundCompleteAcknowledged = true;
    }
    _gameId = view.matchId;
    _handleSnapshot(view.snapshot);
  }

  void _handleSnapshot(PlayerSnapshot snapshot) {
    final previousTurn = _snapshot?.lastPlayedTurn;
    final previousFinishOrder = _snapshot?.scoreState.finishOrder;
    final wasShowingGrandTichuDecision =
        _snapshot != null && _shouldShowGrandTichuDecision(_snapshot!);
    if (!mounted) return;
    if (!snapshot.opponentAwaitingConfirmation) {
      _lastAutoConfirmKey = null;
      _autoConfirmTimer?.cancel();
      _autoConfirmTimer = null;
    }
    setState(() {
      _snapshot = snapshot;
      if (_schupfAckPending && snapshot.schupfReceipts.isEmpty) {
        _schupfAckPending = false;
        _schupfSentCards = <Card>[];
      }
      if (snapshot.schupfReceipts.isEmpty &&
          snapshot.phase != GamePhase.schupf) {
        _schupfSentCards = <Card>[];
      }
      if (_hand.length != snapshot.hand.length) {
        _selectedIndexes.clear();
        _aiSuggestionSelectionOwned = false;
      }
      _hand = List<Card>.from(snapshot.hand)..sort(compareCardsForDisplay);
      final cursor = _handCursorIndex;
      if (cursor != null) {
        _handCursorIndex = _hand.isEmpty
            ? null
            : cursor.clamp(0, _hand.length - 1);
      }
      _trickCards = List<Card>.from(snapshot.deck.turn.cards);
      if (snapshot.scoreState.roundNumber != _defaultWishRoundNumber) {
        _defaultWishFaceFromSchupf = null;
      }
      final dragonKey =
          '${snapshot.lastDragonGiveBy ?? ''}|'
          '${snapshot.lastDragonGiveTo ?? ''}';
      if (snapshot.lastDragonGiveTo == null) {
        _dragonGiveKey = null;
        _dragonGiveTurn = null;
      } else if (_dragonGiveKey != dragonKey) {
        _dragonGiveKey = dragonKey;
        _dragonGiveTurn = snapshot.lastPlayedTurn;
      }
      final isSchupfActive =
          snapshot.phase == GamePhase.schupf &&
          !snapshot.schupfCompletedPlayers.contains(_humanId);
      if (!isSchupfActive) {
        _schupfToLeft = null;
        _schupfToPartner = null;
        _schupfToRight = null;
      }
      _aiSuggestionSelectionOwned = false;

      // Initialize / reset schupf keyboard cursor.
      if (_hasKeyboard && isSchupfActive && _schupfCursorIndex == null) {
        _syncSchupfCursor(defaultToRightMost: true);
      } else if (!isSchupfActive) {
        _schupfCursorIndex = null;
      }

      final isShowingGrandTichuDecision = _shouldShowGrandTichuDecision(
        snapshot,
      );
      if (isShowingGrandTichuDecision && !wasShowingGrandTichuDecision) {
        _grandTichuSelectNo = true;
      }
    });

    _handleTurnEffects(previousTurn, snapshot.lastPlayedTurn);
    if (previousFinishOrder != null && previousFinishOrder.isEmpty) {
      _maybeShowTichuOut(snapshot);
    }
    _maybeShowDragonGiveDialog(snapshot);
    _maybeShowRoundCompleteDialog(snapshot);
    _maybeAutoConfirmOpponentTurn(snapshot);
    _maybeAutoPass(snapshot);
    _maybeAutoSelectFinisher(snapshot);
    unawaited(_maybeApplyAiSuggestion(snapshot));

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _keyboardFocusNode.requestFocus();
    });
  }

  @override
  Future<void> _submitGameAction(GameAction action) async {
    final matchService = _matchService;
    final gameId = _gameId;
    if (gameId == null) {
      throw StateError('Game is not ready.');
    }
    // Whatever the player does replaces a pending auto-pass.
    _autoPassTimer?.cancel();
    _autoPassTimer = null;
    _ownActionInFlight = true;
    final sentOn = _snapshot;
    try {
      await matchService.submitAction(
        gameId,
        GameActionSubmission(
          clientActionId: _nextClientActionId(),
          action: action,
        ),
        accessToken: _sessionHandle.accessToken,
      );
    } finally {
      _ownActionInFlight = false;
      // The turn may have come back while the action was in flight: a local
      // game answers only once the bots have moved. That snapshot was not
      // checked for an auto-pass, so check it now. An unchanged snapshot is
      // the one the player acted on; the next one is checked when it comes.
      final current = _snapshot;
      if (mounted && current != null && !identical(current, sentOn)) {
        _maybeAutoPass(current);
      }
    }
  }

  @override
  Future<void> _acknowledgeRoundSummary() async {
    final snapshot = _snapshot;
    final gameId = _gameId;
    if (snapshot == null || gameId == null) return;

    await _matchService.acknowledgeRoundSummary(
      gameId,
      RoundSummaryAcknowledgement(
        clientActionId: _nextClientActionId(),
        roundNumber: snapshot.scoreState.roundNumber,
      ),
      accessToken: _sessionHandle.accessToken,
    );
  }

  @override
  Future<void> _setAutomatedActionDelay(Duration delay) async {
    final gameId = _gameId;
    if (gameId != null && _matchService is AdjustableAutomatedActionDelay) {
      final delayService = _matchService as AdjustableAutomatedActionDelay;
      await delayService.setMatchAutomatedActionDelay(
        gameId,
        accessToken: _sessionHandle.accessToken,
        delay: delay,
      );
    }
  }

  String _nextClientActionId() =>
      '$_humanId-${++_clientActionCounter}-$_matchRevision';

  @override
  int? _resolveSelfSeat(PlayerSnapshot? snapshot) {
    final currentSeat = _selfSeat;
    if (currentSeat != null) return currentSeat;
    if (snapshot == null) return null;
    for (final player in snapshot.players) {
      if (player.id == _humanId) {
        return player.seat;
      }
    }
    return null;
  }

  @override
  GamePlayer? _playerForRelativeSeat(PlayerSnapshot? snapshot, int seatOffset) {
    if (snapshot == null) return null;
    return playerAtRelativeSeat(
      snapshot.players,
      _resolveSelfSeat(snapshot),
      seatOffset,
    );
  }
}
