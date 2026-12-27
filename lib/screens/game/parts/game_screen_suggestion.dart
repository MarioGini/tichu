part of '../game_screen.dart';

/// Pre-selects the bot's suggested play in the human's hand.
mixin _GameScreenSuggestion on _GameScreenStateBase {
  @override
  Future<void> _maybeApplyAiSuggestion(PlayerSnapshot snapshot) async {
    if (!_options.aiSuggestionEnabled) {
      _clearAiSuggestionSelection();
      return;
    }
    // Without the played cards (an older server) the bot cannot tell which
    // cards are still out: no hint.
    if (snapshot.phase != GamePhase.play ||
        snapshot.playedCards == null ||
        snapshot.scoreState.roundComplete ||
        snapshot.currentPlayerId != _humanId) {
      _clearAiSuggestionSelection();
      return;
    }
    if (snapshot.pendingDragonGiveBy == _humanId) {
      _clearAiSuggestionSelection();
      return;
    }
    if (_schupfAckPending || snapshot.schupfReceipts.isNotEmpty) {
      _clearAiSuggestionSelection();
      return;
    }

    if (snapshot.deck.isLead) {
      _clearAiSuggestionSelection();
      return;
    }

    if (_selectedIndexes.isNotEmpty && !_aiSuggestionSelectionOwned) {
      return;
    }

    final requestId = ++_aiSuggestionRequestId;
    final aiSnapshot = _buildAiSuggestionSnapshot(snapshot);
    final action = await _suggestionAgent.selectTurn(aiSnapshot);
    if (!mounted || requestId != _aiSuggestionRequestId) return;
    // The player picked cards while the bot was thinking.
    if (_selectedIndexes.isNotEmpty && !_aiSuggestionSelectionOwned) return;

    if (action is! PlayTurnAction) {
      _clearAiSuggestionSelection();
      return;
    }

    final suggestedIndexes = _playController.cardIndicesInHand(
      _hand,
      action.cards,
    );
    if (suggestedIndexes.isEmpty) {
      _clearAiSuggestionSelection();
      return;
    }

    final suggestedCards = [for (final index in suggestedIndexes) _hand[index]];
    final suggestedTurn = _playController.resolveSelectedTurn(
      snapshot: snapshot,
      selectedCards: suggestedCards,
      hand: _hand,
    );
    if (suggestedTurn == null) {
      _clearAiSuggestionSelection();
      return;
    }

    setState(() {
      _selectedIndexes
        ..clear()
        ..addAll(suggestedIndexes);
      _aiSuggestionSelectionOwned = true;
    });
  }

  @override
  void _clearAiSuggestionSelection() {
    _aiSuggestionRequestId += 1;
    if (!_aiSuggestionSelectionOwned || _selectedIndexes.isEmpty) return;
    _clearSelection();
  }

  /// The table as the bot at the player's seat sees it (in the play phase,
  /// at the player's turn).
  GameSnapshot _buildAiSuggestionSnapshot(PlayerSnapshot snapshot) {
    final seat = snapshot.seatOf(_humanId);
    int? seatOf(String? id) => id == null ? null : snapshot.seatOf(id);
    return GameSnapshot(
      gameId: snapshot.gameId,
      players: snapshot.players,
      hands: handsFromPlayerView(snapshot, seat, _hand),
      deck: snapshot.deck,
      trickPoints: snapshot.trickPoints,
      currentSeat: seat,
      consecutivePasses: snapshot.consecutivePasses,
      lastPlayedBy: seatOf(snapshot.lastPlayedBy),
      lastPlayedTurn: snapshot.lastPlayedTurn,
      lastDragonGiveBy: seatOf(snapshot.lastDragonGiveBy),
      lastDragonGiveTo: seatOf(snapshot.lastDragonGiveTo),
      scoreState: snapshot.scoreState,
      phase: snapshot.phase,
    );
  }
}
