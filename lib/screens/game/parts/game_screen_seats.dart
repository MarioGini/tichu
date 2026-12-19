part of '../game_screen.dart';

/// The human's hand area and the three other seats around the table.
mixin _GameScreenSeats on _GameScreenStateBase {
  Widget _buildHandArea(BuildContext context, _TableFlags flags) {
    final snapshot = flags.snapshot;
    final lastHand = snapshot == null ? null : lastHandOf(snapshot, _humanId);
    final handArea = PlayerHandArea(
      // If it is the player's own, the last hand view shows it.
      hand: lastHand == null ? _hand : const [],
      selectedIndexes: _selectedIndexes,
      onCardTap: _toggleSelect,
      cursorIndex: _handCursorIndex,
      // Kept for a moment after an auto-pass, so the instant pass does not
      // look like the turn skipped the player.
      isActive:
          flags.showPlayInfo &&
          (snapshot?.currentPlayerId == _humanId || _autoPassHighlight),
      isFinished: flags.isFinished(_humanId),
      finishPosition: flags.finishPositionFor(_humanId),
      showPoints: flags.showPlayerPoints,
      humanScore: flags.roundPointsFor(_humanId),
      humanName: _playerForRelativeSeat(snapshot, 0)?.name,
      humanTichu: flags.humanTichu,
      humanGrandTichu: flags.humanGrandTichu,
      isSchupfActive: flags.isSchupfActive,
      hasSchupfReceipts: flags.hasSchupfReceipts,
      schupfToLeft: _schupfToLeft,
      schupfToPartner: _schupfToPartner,
      schupfToRight: _schupfToRight,
      schupfSentCards: _schupfSentCards,
      schupfReceipts: snapshot?.schupfReceipts ?? const [],
      schupfAckPending: _schupfAckPending,
      schupfCursorIndex: _schupfCursorIndex,
      onSetSchupfSlot: _setSchupfSlot,
      onClearSchupfSlot: _clearSchupfSlot,
      onSubmitSchupf: _submitSchupf,
      onAcknowledgeSchupf: _acknowledgeSchupfReceipts,
    );
    if (lastHand == null) return handArea;
    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        handArea,
        const SizedBox.square(dimension: 8),
        Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: LastHandView(
              lastHand: lastHand,
              localTeam: (_resolveSelfSeat(snapshot) ?? 0) % 2,
            ),
          ),
        ),
      ],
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
    final call = flags.tichuCalls[playerId];
    return OpponentDisplay(
      name: player?.name ?? fallbackName,
      cardCount: flags.snapshot?.opponentCardCounts[playerId] ?? 0,
      isActive:
          flags.showPlayInfo &&
          playerId != null &&
          flags.snapshot?.currentPlayerId == playerId,
      isFinished: playerId != null && flags.isFinished(playerId),
      tichuDeclared: call == TichuCall.tichu || call == TichuCall.grandTichu,
      grandTichuDeclared: call == TichuCall.grandTichu,
      finishPosition: flags.finishPositionFor(playerId),
      isBot: player?.type == PlayerType.automated,
      isOurTeam: isOurTeam,
      teamScore: flags.roundPointsFor(playerId),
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
