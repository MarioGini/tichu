part of '../game_screen.dart';

/// Values derived from the current snapshot that decide what the table shows.
class _TableFlags {
  _TableFlags({
    required this.snapshot,
    required this.isSchupfActive,
    required this.hasSchupfReceipts,
    required this.pendingReceipts,
    required this.isPlayPhase,
    required this.humanCall,
    required this.lastHand,
  });

  final PlayerSnapshot? snapshot;
  final bool isSchupfActive;
  final bool hasSchupfReceipts;
  final bool pendingReceipts;

  /// Play phase of a running round (no turn actions once the round is over).
  final bool isPlayPhase;
  final TichuCall? humanCall;

  /// The hand a player was left with, once the round is over.
  final LastHand? lastHand;

  /// Points, turn indicators and turn actions are shown together.
  bool get showPlayInfo => isPlayPhase && !pendingReceipts;

  /// Each player's points: during play, and on the finished table until
  /// the round summary.
  bool get showPlayerPoints =>
      showPlayInfo || (scoreState?.roundComplete ?? false);
  bool get humanTichu =>
      humanCall == TichuCall.tichu || humanCall == TichuCall.grandTichu;
  bool get humanGrandTichu => humanCall == TichuCall.grandTichu;
  ScoreState? get scoreState => snapshot?.scoreState;
  Map<String, TichuCall> get tichuCalls =>
      scoreState?.tichuCalls ?? const <String, TichuCall>{};

  int roundPointsFor(String? playerId) =>
      playerId == null ? 0 : scoreState?.playerRoundPoints[playerId] ?? 0;

  int? finishPositionFor(String? playerId) {
    if (playerId == null) return null;
    final index = (scoreState?.finishOrder ?? const <String>[]).indexOf(
      playerId,
    );
    return index == -1 ? null : index + 1;
  }

  bool isFinished(String? playerId) {
    final cardsLeft = snapshot?.opponentCardCounts[playerId];
    return cardsLeft == 0 || finishPositionFor(playerId) != null;
  }
}

mixin _GameScreenView on _GameScreenStateBase, _GameScreenSeats {
  _TableFlags _tableFlags() {
    final snapshot = _snapshot;
    final scoreState = snapshot?.scoreState;
    final receipts = snapshot?.schupfReceipts ?? const <SchupfReceipt>[];
    return _TableFlags(
      snapshot: snapshot,
      isSchupfActive: snapshot != null && _isSchupfing(snapshot),
      hasSchupfReceipts: !_schupfAckPending && receipts.isNotEmpty,
      pendingReceipts: _schupfAckPending || receipts.isNotEmpty,
      isPlayPhase:
          snapshot?.phase == GamePhase.play &&
          !(scoreState?.roundComplete ?? false) &&
          !(scoreState?.gameComplete ?? false),
      humanCall: scoreState?.tichuCalls[_humanId],
      lastHand: snapshot == null ? null : lastHandOf(snapshot, _humanId),
    );
  }

  Widget _buildTable(BuildContext context) {
    final flags = _tableFlags();
    final snapshot = flags.snapshot;
    final scoreState = flags.scoreState;
    final partnerPlayer = _playerForRelativeSeat(snapshot, TableSeat.partner);
    final leftPlayer = _playerForRelativeSeat(snapshot, TableSeat.left);
    final rightPlayer = _playerForRelativeSeat(snapshot, TableSeat.right);
    final landscape = isLandscapeTable(MediaQuery.sizeOf(context));
    final showPending = flags.isPlayPhase;

    return Scaffold(
      body: Focus(
        focusNode: _keyboardFocusNode,
        autofocus: true,
        onKeyEvent: (node, event) => _handleKeyEvent(event),
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Its own layer: the overlays animate above it without
            // repainting the table.
            RepaintBoundary(
              child: SafeArea(
                child: GameBoard(
                  expandHand:
                      snapshot?.phase == GamePhase.schupf ||
                      flags.pendingReceipts,
                  topBarLeading: TopBarButton(
                    tooltip: 'Leave table',
                    icon: Icons.arrow_back_rounded,
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  topBarCenter: scoreState == null
                      ? const SizedBox.shrink()
                      : ScoreBar(
                          scoreState: scoreState,
                          isTeamOne: _localTeam(snapshot) == 0,
                        ),
                  topBarTrailing: TopBarButton(
                    tooltip: 'Options',
                    icon: Icons.settings,
                    onPressed: _showOptionsDialog,
                  ),
                  reserveTopPendingSlot: showPending,
                  reserveSidePendingSlots: showPending,
                  lastHand: _seatLastHand(flags),
                  topOpponent: _buildOpponent(
                    flags,
                    player: partnerPlayer,
                    fallbackName: 'Partner',
                    isOurTeam: true,
                    pill: landscape,
                  ),
                  topPendingSlot: _buildPendingSlot(
                    playerId: partnerPlayer?.id,
                    showPending: showPending,
                    label: landscape ? partnerPlayer?.name : null,
                  ),
                  leftOpponent: _buildOpponent(
                    flags,
                    player: leftPlayer,
                    fallbackName: 'Left Opponent',
                    isOurTeam: false,
                    pill: landscape,
                  ),
                  leftPendingSlot: _buildPendingSlot(
                    playerId: leftPlayer?.id,
                    showPending: showPending,
                  ),
                  rightPendingSlot: _buildPendingSlot(
                    playerId: rightPlayer?.id,
                    showPending: showPending,
                  ),
                  rightOpponent: _buildOpponent(
                    flags,
                    player: rightPlayer,
                    fallbackName: 'Right Opponent',
                    isOurTeam: false,
                    pill: landscape,
                  ),
                  // Nothing is played before the play phase: no empty box.
                  trickArea: snapshot?.phase == GamePhase.play
                      ? _buildTrickArea(flags)
                      : const SizedBox.shrink(),
                  // Selecting a card animates only the hand.
                  handArea: RepaintBoundary(child: _buildHandArea(flags)),
                  actionBar: _buildActionBar(flags),
                ),
              ),
            ),
            if (_bombShowing)
              BombOverlay(
                key: ValueKey(_bombEventId),
                onDone: () => setState(() => _bombShowing = false),
              ),
            // Swallows taps on the table while it plays.
            if (_celebrating) const ModalBarrier(dismissible: false),
            if (_tichuOutEvent case final event?)
              TichuOutOverlay(
                key: ValueKey(_tichuOutEventId),
                celebration: event.celebration,
                isPositive: event.isPositive,
                onDone: _endCelebration,
              ),
            if (_showKeyboardHelp)
              KeyboardHelpOverlay(
                onClose: () => setState(() => _showKeyboardHelp = false),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildTrickArea(_TableFlags flags) {
    final snapshot = flags.snapshot;
    String nameOf(String id) =>
        snapshot?.players
            .where((player) => player.id == id)
            .firstOrNull
            ?.name ??
        'Unknown';

    var trickLabel = '';
    final lastPlayedBy = snapshot?.lastPlayedBy;
    if (_trickCards.isNotEmpty && lastPlayedBy != null) {
      trickLabel = 'Played by ${nameOf(lastPlayedBy)}';
    } else if (snapshot != null && _dogOnTable(snapshot)) {
      trickLabel = 'Dog: lead to ${nameOf(snapshot.currentPlayerId)}';
    }
    var dragonLabel = '';
    final dragonTarget = snapshot?.lastDragonGiveTo;
    if (_dragonGiveTurn != null &&
        snapshot?.lastPlayedTurn == _dragonGiveTurn &&
        dragonTarget != null) {
      dragonLabel = '${nameOf(dragonTarget)} receives dragon';
    }

    return TrickDisplay(
      cards: _trickCards,
      cardUnderPhoenix: snapshot?.cardUnderPhoenix,
      currentWinnerLabel: trickLabel,
      dragonGiveLabel: dragonLabel,
      activeWish: snapshot?.activeWish ?? CardFace.none,
      trickPoints: snapshot?.trickPoints ?? 0,
      showTrickPoints: flags.showPlayInfo,
    );
  }

  Widget _buildActionBar(_TableFlags flags) {
    final snapshot = flags.snapshot;
    final showTurnActions = flags.showPlayInfo;
    final canPlayAny = snapshot != null && _canPlayAny(snapshot);
    final canPass = snapshot != null && _canPass(snapshot);
    final showGrandTichuDecision =
        snapshot != null && _shouldShowGrandTichuDecision(snapshot);
    final roundComplete = flags.scoreState?.roundComplete ?? false;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_roundEndHold != null)
          RoundEndHoldButton(onPressed: _endRoundEndHold),
        if (showGrandTichuDecision)
          GrandTichuBanner(
            selectNo: _grandTichuSelectNo,
            isPending: _grandTichuDialogOpen,
            onDecision: (call) => unawaited(_submitGrandTichuDecision(call)),
          ),
        ActionBar(
          showTurnActions: showTurnActions,
          showBomb: showTurnActions && (snapshot?.hasBombInHand ?? false),
          isPlayEnabled:
              snapshot != null &&
              _canPlaySelected(snapshot) &&
              !_ownMoveInFlight &&
              !flags.pendingReceipts,
          isBombEnabled:
              snapshot != null &&
              snapshot.canBomb &&
              !_ownMoveInFlight &&
              !flags.pendingReceipts,
          isPassEnabled: showTurnActions && canPass && !_ownMoveInFlight,
          isPassPreferred:
              showTurnActions &&
              snapshot?.currentPlayerId == _humanId &&
              !(snapshot?.opponentAwaitingConfirmation ?? false) &&
              canPass &&
              !canPlayAny,
          showDeclareTichu:
              !roundComplete &&
              !showGrandTichuDecision &&
              ((snapshot != null && snapshot.phase != GamePhase.play) ||
                  (snapshot?.canCallTichu ?? false)) &&
              !flags.humanTichu,
          onPlay: _playSelected,
          onBomb: _playBomb,
          onPass: _pass,
          onDeclareTichu: _declareTichu,
        ),
      ],
    );
  }
}
