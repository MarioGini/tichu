part of '../game_screen.dart';

mixin _GameScreenHelpers on _GameScreenStateBase {
  @override
  void _handleTurnEffects(TichuTurn? previous, TichuTurn? current) {
    if (current == null || previous == current) return;
    if (current.type == TurnType.dog) {
      unawaited(SoundEffects.playDog());
    } else if (current.type == TurnType.bomb) {
      unawaited(SoundEffects.playBomb());
      // The overlay starts with the sound it is timed to.
      setState(() {
        _bombEventId++;
        _bombShowing = true;
      });
    }
  }

  @override
  void _announceCall(TichuCall call) {
    switch (call) {
      case TichuCall.none:
        break;
      case TichuCall.tichu:
        unawaited(SoundEffects.playTichu());
      case TichuCall.grandTichu:
        unawaited(SoundEffects.playGrandTichu());
    }
  }

  @override
  void _maybeAutoConfirmOpponentTurn(PlayerSnapshot snapshot) {
    if (!snapshot.opponentAwaitingConfirmation) return;
    if (snapshot.scoreState.roundComplete) return;
    // Resumed when the celebration ends.
    if (_celebrating) return;
    final pendingPlayer = snapshot.pendingOpponentPlayerId;
    if (pendingPlayer == null) return;
    if (pendingPlayer == _humanId) return;

    final pendingKey = [
      snapshot.gameId,
      pendingPlayer,
      snapshot.pendingOpponentPass.toString(),
      snapshot.pendingOpponentCards.map((card) => card.hashCode).join(','),
    ].join('|');

    if (_lastAutoConfirmKey == pendingKey) return;
    _lastAutoConfirmKey = pendingKey;

    // The others see this move only after this player's play has been up.
    final lead =
        _ownPlayShownUntil?.difference(DateTime.now()) ?? Duration.zero;
    final delay = _opponentDelay + (lead.isNegative ? Duration.zero : lead);
    _autoConfirmTimer?.cancel();
    _autoConfirmTimer = Timer(delay, () {
      if (!mounted) return;
      if (_snapshot?.opponentAwaitingConfirmation != true) return;
      if (_celebrating) {
        // Started before the celebration: asked again when it ends.
        _lastAutoConfirmKey = null;
        return;
      }
      unawaited(_confirmOpponentTurn());
    });
  }

  @override
  void _maybeAutoPass(PlayerSnapshot snapshot) {
    _logAutoPass('check', snapshot);
    if (!_shouldAutoPass(snapshot)) {
      _autoPassTimer?.cancel();
      _autoPassTimer = null;
      return;
    }
    // Already scheduled for this turn.
    if (_autoPassTimer?.isActive ?? false) return;

    // On passes right away (outside the current sync), Limited after a
    // delay like a pass by hand.
    final delay = _options.autoPassMode == AutoPassMode.on
        ? Duration.zero
        : autoPassDelay(_autoPassRandom);
    _autoPassTimer = Timer(delay, () {
      _autoPassTimer = null;
      if (!mounted) return;
      final current = _snapshot;
      if (current == null) return;
      _logAutoPass('fire', current);
      if (!_shouldAutoPass(current)) return;
      _holdAutoPassHighlight();
      unawaited(_pass());
    });
  }

  /// Keeps the hand's turn highlight for a moment after an auto-pass, so
  /// the instant pass does not look like the turn skipped the player.
  void _holdAutoPassHighlight() {
    setState(() => _autoPassHighlight = true);
    _autoPassHighlightTimer?.cancel();
    _autoPassHighlightTimer = Timer(autoPassHighlightDuration, () {
      _autoPassHighlightTimer = null;
      if (mounted) setState(() => _autoPassHighlight = false);
    });
  }

  /// Logs why auto-pass does or does not pass ([event] 'check' on a view,
  /// 'fire' when its timer runs out), while the player is to answer a
  /// trick; for finding why it did not pass on someone's device.
  void _logAutoPass(String event, PlayerSnapshot snapshot) {
    final gameId = _gameId;
    if (gameId == null) return;
    if (snapshot.phase != GamePhase.play) return;
    if (snapshot.currentPlayerId != _humanId) return;
    if (snapshot.deck.turn.cards.isEmpty) return;
    final legal = _playController.firstPlayable(
      snapshot: snapshot,
      humanId: _humanId,
      hand: _hand,
      schupfAckPending: _schupf.ackPending,
    );
    final data = <String, Object?>{
      'event': event,
      'pass': _shouldAutoPass(snapshot),
      'mode': _options.autoPassMode.name,
      'celebrating': _celebrating,
      'roundComplete': snapshot.scoreState.roundComplete,
      'ownMoveInFlight': _ownMoveInFlight,
      'canPass': _canPass(snapshot),
      'canPlayAny': _canPlayAny(snapshot),
      'legal': legal == null ? null : cardLabels(legal),
      'hand': cardLabels(_hand),
      'trick': cardLabels(snapshot.deck.turn.cards),
      'trickType': snapshot.deck.turn.type.name,
      'wish': snapshot.deck.wish.name,
      'schupfAckPending': _schupf.ackPending,
      'schupfReceipts': snapshot.schupfReceipts.length,
      'awaitingConfirmation': snapshot.opponentAwaitingConfirmation,
      'dragonGiveBy': snapshot.pendingDragonGiveBy,
      'round': snapshot.scoreState.roundNumber,
    };
    final key = data.toString();
    if (key == _lastAutoPassLog) return;
    _lastAutoPassLog = key;
    _clientLog.add(
      'auto-pass',
      matchId: gameId,
      playerId: _humanId,
      data: {...data, 'revision': _matchRevision},
    );
  }

  /// Whether the game passes for the player now. Checked again on every
  /// view, when a celebration ends and when the mode changes; a condition
  /// that clears without one of those must not block it.
  bool _shouldAutoPass(PlayerSnapshot snapshot) {
    if (_options.autoPassMode == AutoPassMode.off) return false;
    if (_celebrating) return false;
    // A double victory ends the round while others still hold cards.
    if (snapshot.scoreState.roundComplete) return false;
    if (_ownMoveInFlight) return false;
    // Whose turn it is, a lead, the wish, the Dragon gift, schupf receipts.
    if (!_canPass(snapshot)) return false;
    if (_canPlayAny(snapshot)) return false;
    return _options.autoPassMode == AutoPassMode.on ||
        holdsTooFewCards(snapshot.deck.turn, _hand.length);
  }

  @override
  void _maybeAutoSelectFinisher(PlayerSnapshot snapshot) {
    if (snapshot.scoreState.roundComplete) return;
    final shouldAutoSelect = _playController.shouldAutoSelectFinisher(
      snapshot: snapshot,
      humanId: _humanId,
      hand: _hand,
      schupfAckPending: _schupf.ackPending,
      hasSelectedCards: _selectedIndexes.isNotEmpty,
    );
    if (!shouldAutoSelect) {
      return;
    }

    setState(() {
      _selectedIndexes
        ..clear()
        ..addAll(List<int>.generate(_hand.length, (index) => index));
    });
  }

  @override
  List<Card> _selectedCards() {
    final selected = <Card>[];
    for (var i = 0; i < _hand.length; i++) {
      if (_selectedIndexes.contains(i)) {
        selected.add(_hand[i]);
      }
    }
    return selected;
  }

  @override
  TichuTurn? _resolveSelectedTurn(PlayerSnapshot snapshot) =>
      _playController.resolveSelectedTurn(
        snapshot: snapshot,
        selectedCards: _selectedCards(),
        hand: _hand,
      );

  @override
  bool _canPlaySelected(PlayerSnapshot snapshot) =>
      _playController.canPlaySelected(
        snapshot: snapshot,
        humanId: _humanId,
        hand: _hand,
        selectedCards: _selectedCards(),
        schupfAckPending: _schupf.ackPending,
      );

  @override
  bool _canPlayAny(PlayerSnapshot snapshot) => _playController.canPlayAny(
    snapshot: snapshot,
    humanId: _humanId,
    hand: _hand,
    schupfAckPending: _schupf.ackPending,
  );

  @override
  bool _canPass(PlayerSnapshot snapshot) => _playController.canPass(
    snapshot: snapshot,
    humanId: _humanId,
    hand: _hand,
    schupfAckPending: _schupf.ackPending,
  );

  @override
  void _showSnack(String message) {
    if (!mounted) return;
    showMessage(context, message);
  }
}
