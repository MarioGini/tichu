part of '../game_screen.dart';

/// The human's hand area and the three other seats around the table.
mixin _GameScreenSeats on _GameScreenStateBase {
  Widget _buildHandArea(_TableFlags flags) {
    final snapshot = flags.snapshot;
    final lastHand = flags.lastHand;
    final seat = snapshot?.seatOf(_humanId);
    final ownLastHand = lastHand?.player.id == _humanId ? lastHand : null;
    final handArea = PlayerHandArea(
      hand: _hand,
      selectedIndexes: ownLastHand == null ? _selectedIndexes : const {},
      onCardTap: _toggleSelect,
      cursorIndex: _handCursorIndex,
      // Kept for a moment after an auto-pass, so the instant pass does not
      // look like the turn skipped the player.
      isActive:
          flags.showPlayInfo &&
          (snapshot?.currentPlayerId == _humanId || _autoPassHighlight),
      // Left with cards, the player never went out.
      isFinished: ownLastHand == null && flags.finishPositionOf(seat) != null,
      finishPosition: ownLastHand == null ? flags.finishPositionOf(seat) : null,
      showPoints: flags.showPlayerPoints,
      humanScore: flags.roundPointsOf(seat),
      humanName: _playerForRelativeSeat(snapshot, 0)?.name,
      humanTichu: flags.humanTichu,
      humanGrandTichu: flags.humanGrandTichu,
      isSchupfActive: flags.isSchupfActive,
      showSchupfReceipts: flags.showSchupfReceipts,
      schupfSelection: _schupf,
      schupfReceipts: snapshot?.schupfReceipts ?? const [],
      schupfCursorIndex: _schupfCursorIndex,
      headerNote: ownLastHand == null
          ? null
          : LastHandPoints(
              lastHand: ownLastHand,
              localTeam: _localTeam(snapshot),
            ),
      onSetSchupfSlot: _setSchupfSlot,
      onClearSchupfSlot: _clearSchupfSlot,
      onSubmitSchupf: _submitSchupf,
      onAcknowledgeSchupf: _acknowledgeSchupfReceipts,
    );
    // The gold frame, for those who cannot see it; the dragon's receiver is
    // chosen first, in a dialog.
    final yourTurn =
        flags.showPlayInfo &&
        snapshot?.currentPlayerId == _humanId &&
        snapshot?.pendingDragonGiveBy == null;
    return Semantics(
      label: yourTurn ? 'Your turn' : null,
      // Nothing is played any more.
      child: IgnorePointer(ignoring: ownLastHand != null, child: handArea),
    );
  }

  /// The last hand of a finished round below the seat of the other player
  /// who was left with it. The player's own stays in their hand area.
  SeatLastHand? _seatLastHand(_TableFlags flags) {
    final lastHand = flags.lastHand;
    if (lastHand == null || lastHand.player.id == _humanId) return null;
    final seats = [TableSeat.left, TableSeat.partner, TableSeat.right];
    return (
      seat: seats.firstWhere(
        (seat) =>
            _playerForRelativeSeat(flags.snapshot, seat)?.id ==
            lastHand.player.id,
      ),
      view: LastHandView(
        lastHand: lastHand,
        localTeam: _localTeam(flags.snapshot),
      ),
    );
  }

  OpponentDisplay _buildOpponent(
    _TableFlags flags, {
    required GamePlayer? player,
    required String fallbackName,
    required bool isOurTeam,
    bool pill = false,
  }) {
    final playerId = player?.id;
    final cardCount = flags.snapshot?.opponentCardCounts[playerId];
    final call = flags.callOf(player?.seat);
    final finishPosition = flags.finishPositionOf(player?.seat);
    return OpponentDisplay(
      name: player?.name ?? fallbackName,
      cardCount: cardCount ?? 0,
      isActive:
          flags.showPlayInfo &&
          playerId != null &&
          flags.snapshot?.currentPlayerId == playerId,
      isFinished: cardCount == 0 || finishPosition != null,
      tichuDeclared: call != TichuCall.none,
      grandTichuDeclared: call == TichuCall.grandTichu,
      finishPosition: finishPosition,
      isBot: player?.type == PlayerType.automated,
      isOurTeam: isOurTeam,
      teamScore: flags.roundPointsOf(player?.seat),
      showPoints: flags.showPlayerPoints,
      pill: pill,
    );
  }

  Widget _buildPendingSlot({
    required String? playerId,
    required bool showPending,
    String? label,
  }) {
    final snapshot = _snapshot;
    final isActive =
        showPending &&
        snapshot != null &&
        snapshot.pendingOpponentPlayerId == playerId;
    return PendingPlaySlot(
      cards: isActive ? snapshot.pendingOpponentCards : const [],
      isPassed: isActive && snapshot.pendingOpponentPass,
      label: label,
    );
  }
}
