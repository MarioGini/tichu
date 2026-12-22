part of '../game_screen.dart';

mixin _GameScreenActions on _GameScreenStateBase {
  @override
  void _toggleSelect(int index) {
    final snapshot = _snapshot;
    setState(() {
      _aiSuggestionSelectionOwned = false;
      // A keyboard cursor follows the card picked by mouse or touch.
      if (_handCursorIndex != null) _handCursorIndex = index;
      if (_selectedIndexes.contains(index)) {
        _selectedIndexes.remove(index);
      } else if (snapshot == null) {
        _selectedIndexes.add(index);
      } else {
        // Following a trick, a tapped card picks the whole play it belongs
        // to rather than turning the selection into an invalid mix.
        final next = _playController.selectionAfterTap(
          snapshot: snapshot,
          humanId: _humanId,
          hand: _hand,
          selected: _selectedIndexes,
          tapped: index,
          schupfAckPending: _schupfAckPending,
        );
        _selectedIndexes
          ..clear()
          ..addAll(next);
      }
    });
    _requestKeyboardFocus();
  }

  /// Deselects every card; nothing once the player has left the table (a
  /// move's answer may come after that).
  @override
  void _clearSelection() {
    if (!mounted) return;
    setState(() {
      _selectedIndexes.clear();
      _aiSuggestionSelectionOwned = false;
    });
  }

  @override
  Future<void> _startRound() async {
    if (_gameId == null || !_roundCompleteAcknowledged) return;
    await _acknowledgeRoundSummary();
  }

  @override
  Future<void> _playSelected() async {
    final snapshot = _snapshot;
    if (snapshot == null || _selectedIndexes.isEmpty) return;

    var selectedTurn = _resolveSelectedTurn(snapshot);
    if (selectedTurn == null) {
      _showSnack('Selected cards do not form a valid play.');
      return;
    }

    final readings = _playController.fullHouseReadings(
      snapshot: snapshot,
      selectedCards: _selectedCards(),
      hand: _hand,
    );
    if (readings.length > 1) {
      final chosen = await _promptPhoenixFullHouse(readings);
      if (!mounted || chosen == null) return;
      selectedTurn = chosen;
    }

    var inputWish = CardFace.none;
    if (_playController.requiresWishInput(selectedTurn)) {
      CardFace? defaultWish;
      final schupfWish = _defaultWishFaceFromSchupf;
      if (schupfWish != null && isWishableFace(schupfWish)) {
        defaultWish = schupfWish;
      }
      final wish = await _promptWish(defaultWish: defaultWish);
      if (!mounted) return;
      if (wish == null) return;
      inputWish = wish;
    }

    try {
      await _submitGameAction(
        PlayTurnAction(
          playerId: _humanId,
          cards: selectedTurn.cards,
          inputWish: inputWish,
        ),
      );
      _clearSelection();
    } on Exception catch (error) {
      _showSnack(error.toString());
    }
  }

  @override
  Future<void> _playBomb() async {
    final snapshot = _snapshot;
    if (snapshot == null) return;

    if (snapshot.schupfReceipts.isNotEmpty || _schupfAckPending) return;
    if (snapshot.phase != GamePhase.play) return;
    if (snapshot.pendingDragonGiveBy == _humanId) return;

    final playableBomb = _playController.firstPlayableBomb(
      snapshot.deck,
      _hand,
    );

    if (playableBomb == null) {
      _showSnack('No bomb can beat the current play.');
      return;
    }

    setState(() {
      _selectedIndexes
        ..clear()
        ..addAll(_playController.cardIndicesInHand(_hand, playableBomb.cards));
      _aiSuggestionSelectionOwned = false;
    });

    try {
      await _submitGameAction(
        PlayTurnAction(playerId: _humanId, cards: playableBomb.cards),
      );
      _clearSelection();
    } on Exception catch (error) {
      _showSnack(error.toString());
    }
  }

  @override
  Future<void> _confirmOpponentTurn() async {
    final snapshot = _snapshot;
    if (snapshot == null || !snapshot.opponentAwaitingConfirmation) {
      return;
    }

    try {
      await _submitGameAction(ConfirmOpponentTurnAction(playerId: _humanId));
    } on Exception catch (error) {
      _showSnack(error.toString());
    }
  }

  @override
  Future<void> _pass() async {
    final snapshot = _snapshot;
    if (snapshot == null) return;
    if (!_canPass(snapshot)) return;
    try {
      await _submitGameAction(PassAction(playerId: _humanId));
      _clearSelection();
    } on Exception catch (error) {
      final gameId = _gameId;
      if (gameId != null) {
        _clientLog.add(
          'pass-failed',
          matchId: gameId,
          playerId: _humanId,
          data: {'error': '$error', 'revision': _matchRevision},
        );
      }
      _showSnack(error.toString());
    }
  }

  @override
  Future<void> _declareTichu() async {
    final snapshot = _snapshot;
    if (snapshot == null) {
      return;
    }
    final canDeclarePrePlay = snapshot.phase != GamePhase.play;
    if (!snapshot.canCallTichu && !canDeclarePrePlay) return;
    try {
      await _submitGameAction(CallTichuAction(playerId: _humanId));
    } on Exception catch (error) {
      _showSnack(error.toString());
    }
  }

  @override
  Future<void> _acknowledgeSchupfReceipts() async {
    final snapshot = _snapshot;
    if (snapshot == null) return;
    if (_schupfAckPending) return;
    setState(() {
      _schupfAckPending = true;
    });
    try {
      await _submitGameAction(AcknowledgeSchupfAction(playerId: _humanId));
    } on Exception catch (error) {
      if (mounted) {
        setState(() {
          _schupfAckPending = false;
        });
      }
      _showSnack(error.toString());
    }
  }
}
