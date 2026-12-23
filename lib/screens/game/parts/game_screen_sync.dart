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

    // Which build each device runs, e.g. a guest that did not reload.
    _clientLog.add(
      'match-open',
      matchId: matchId,
      playerId: _humanId,
      data: {'seat': _sessionHandle.seat},
    );
    _matchSubscription = _matchService
        .watchMatch(matchId, accessToken: _sessionHandle.accessToken)
        .listen(_handleMatchView, onError: _handleMatchError);
    if (!mounted) return;
    setState(() {
      _gameId = matchId;
    });
    await _applyOpponentDelay();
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

  @override
  Duration get _opponentDelay =>
      Duration(milliseconds: (_options.opponentDelaySeconds * 1000).round());

  void _handleMatchView(GameMatchView view) {
    _waitingViews.add(view);
    if (_personsPlayTimer == null) _showWaitingViews();
  }

  /// Shows the waiting views in order. A person's play is first shown at
  /// their seat for as long as a bot's, then on the table; only the latest
  /// one when several wait, so that the screen keeps up.
  void _showWaitingViews() {
    while (_waitingViews.isNotEmpty) {
      final shown = _snapshot;
      final play = shown == null
          ? null
          : _waitingViews.first.snapshot.personsPlaySince(shown);
      if (shown != null &&
          play != null &&
          _opponentDelay > Duration.zero &&
          !_laterPlayWaits()) {
        _handleSnapshot(shown.withPendingPlay(play.playerId, play.cards));
        _personsPlayTimer = Timer(_opponentDelay, () {
          _personsPlayTimer = null;
          _applyView(_waitingViews.removeFirst());
          _showWaitingViews();
        });
        return;
      }
      _applyView(_waitingViews.removeFirst());
    }
  }

  bool _laterPlayWaits() {
    var previous = _waitingViews.first.snapshot;
    for (final view in _waitingViews.skip(1)) {
      if (view.snapshot.personsPlaySince(previous) != null) return true;
      previous = view.snapshot;
    }
    return false;
  }

  /// Tells when a bot takes over the seat of a person or hands it back.
  void _announceSeatChanges(GameMatchView view) {
    final before = {
      for (final player in _snapshot?.players ?? const <GamePlayer>[])
        player.id: player.type,
    };
    final taken = <String>[];
    final back = <String>[];
    for (final player in view.snapshot.players) {
      if (player.id == _humanId) {
        // Told once the seat is theirs again.
        if (player.type != PlayerType.human) continue;
        if (view.seatTakenWhileOffline && !_seatWasTaken) {
          _showSnack('You were offline, so a bot played for you.');
        }
        _seatWasTaken = view.seatTakenWhileOffline;
      } else if ((before[player.id] ?? player.type) != player.type) {
        (player.type == PlayerType.human ? back : taken).add(player.name);
      }
    }
    if (taken.isNotEmpty) {
      _showSnack('A bot now plays for ${joinNames(taken)}.');
    }
    if (back.isNotEmpty) {
      _showSnack('${joinNames(back)} ${back.length == 1 ? 'is' : 'are'} back.');
    }
  }

  void _applyView(GameMatchView view) {
    _announceSeatChanges(view);
    final otherPeople = view.snapshot.players.any(
      (player) => player.id != _humanId && player.type == PlayerType.human,
    );
    if (otherPeople &&
        view.snapshot.phase == GamePhase.play &&
        view.snapshot.hand.length < _hand.length) {
      _ownPlayShownUntil = DateTime.now().add(_opponentDelay);
    }
    _matchRevision = view.revision;
    _selfSeat = view.selfSeat;
    _gameId = view.matchId;
    _awaitingNextRound.value = [
      for (final id in view.awaitingRoundAcknowledgement)
        if (id != _humanId)
          for (final player in view.snapshot.players)
            if (player.id == id) player.name,
    ];
    _handleSnapshot(view.snapshot);
  }

  void _handleSnapshot(PlayerSnapshot snapshot) {
    final previousTurn = _snapshot?.lastPlayedTurn;
    final previousScore = _snapshot?.scoreState;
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
      if (_ownMove?.hasLanded(snapshot, _humanId) ?? false) _ownMove = null;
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
      _trickCards = _cardsOnTable(snapshot);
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
      if (!_isSchupfing(snapshot)) {
        _schupf = const SchupfSelection();
        _schupfCursorIndex = null;
      } else if (_schupfCursorIndex == null) {
        _syncSchupfCursor();
      }

      final isShowingGrandTichuDecision = _shouldShowGrandTichuDecision(
        snapshot,
      );
      if (isShowingGrandTichuDecision && !wasShowingGrandTichuDecision) {
        _grandTichuSelectNo = true;
      }
    });

    _handleTurnEffects(previousTurn, snapshot.lastPlayedTurn);
    if (previousScore != null) {
      _announceCall(snapshot.scoreState.newCallSince(previousScore));
      _maybeShowTichuOut(previousScore.finishOrder, snapshot);
    }
    _maybeShowDragonGiveDialog(snapshot);
    _closeRoundSummaryOnNewRound(snapshot);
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

  /// Sends [action], decided on the view of [revision] (default: the
  /// latest one).
  @override
  Future<void> _submitGameAction(GameAction action, {int? revision}) async {
    final matchService = _matchService;
    final gameId = _gameId;
    if (gameId == null) {
      throw StateError('Game is not ready.');
    }
    // Whatever the player does replaces a pending auto-pass.
    _autoPassTimer?.cancel();
    _autoPassTimer = null;
    _OwnMove? move;
    if (action is PassAction || action is PlayTurnAction) {
      move = _OwnMove(
        handSize: _hand.length,
        onTurn: _snapshot?.currentPlayerId == _humanId,
      );
      setState(() => _ownMove = move);
    }
    try {
      await matchService.submitAction(
        gameId,
        GameActionSubmission(
          clientActionId: _nextClientActionId(),
          action: action,
          revision: revision ?? _matchRevision,
        ),
        accessToken: _sessionHandle.accessToken,
      );
    } finally {
      // Not a later move's: this one may have landed before its answer.
      if (move != null && identical(_ownMove, move)) {
        _ownMove = null;
        if (mounted) setState(() {});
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
  Future<void> _applyOpponentDelay() async {
    final delay = _opponentDelay;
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

  /// The local player's team (0 = even seats, 1 = odd seats).
  @override
  int _localTeam(PlayerSnapshot? snapshot) =>
      (_resolveSelfSeat(snapshot) ?? 0) % 2;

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

/// Whether the last play was the Dog and nobody has led since: the engine
/// clears the trick as soon as the Dog hands the lead on.
bool _dogOnTable(PlayerSnapshot snapshot) =>
    snapshot.deck.turn.cards.isEmpty &&
    snapshot.lastPlayedTurn?.type == TurnType.dog;

/// The cards the table shows: the trick, or the Dog until the next lead.
List<Card> _cardsOnTable(PlayerSnapshot snapshot) => List<Card>.from(
  _dogOnTable(snapshot)
      ? snapshot.lastPlayedTurn!.cards
      : snapshot.deck.turn.cards,
);
