part of '../game_screen.dart';

/// The human's hand area and the three other seats around the table.
mixin _GameScreenSeats on _GameScreenStateBase {
  Widget _buildHandArea(BuildContext context, _TableFlags flags) {
    final snapshot = flags.snapshot;
    final scoreState = flags.scoreState;
    // The match-end banner expects 0 = the local player's team.
    final absoluteWinningTeam = scoreState?.winningTeam;
    final winningTeam = absoluteWinningTeam == null
        ? null
        : (absoluteWinningTeam == (_resolveSelfSeat(snapshot) ?? 0) % 2
              ? 0
              : 1);
    final lastHand = snapshot == null ? null : lastHandOf(snapshot, _humanId);
    final showMatchEndBanner =
        (scoreState?.gameComplete ?? false) && winningTeam != null;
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
      showMatchEndBanner: showMatchEndBanner,
      winningTeam: winningTeam,
      onMatchContinue: () => Navigator.of(context).pop(),
    );
    if (lastHand == null) return handArea;
    // The wide match banner has no room next to the cards in portrait.
    final stacked =
        showMatchEndBanner && !isLandscapeTable(MediaQuery.sizeOf(context));
    return Flex(
      direction: stacked ? Axis.vertical : Axis.horizontal,
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (stacked) SizedBox(height: 56, child: handArea) else handArea,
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
