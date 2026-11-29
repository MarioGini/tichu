part of 'table_authority.dart';

/// [GameMatchService] side of [TableAuthority].
mixin _LocalMatchApi on _LocalTableBase
    implements GameMatchService, AdjustableAutomatedActionDelay {
  @override
  Stream<GameMatchView> watchMatch(
    String matchId, {
    required String accessToken,
  }) async* {
    final resolved = _requireActiveMatch(matchId, accessToken);
    final current = resolved.lobby.latestMatchState;
    if (current != null) {
      yield _roundTripMatchView(
        _buildMatchView(resolved.lobby, resolved.participant, current),
      );
    }
    yield* resolved.lobby.matchEvents.stream.map(
      (event) => _roundTripMatchView(
        _buildMatchView(resolved.lobby, resolved.participant, event),
      ),
    );
  }

  @override
  Stream<GameMatchConnectionSnapshot> watchConnection(
    String matchId, {
    required String accessToken,
  }) async* {
    final resolved = _requireActiveMatch(matchId, accessToken);
    final current = resolved.lobby.lastConnectionSnapshot;
    if (current != null) {
      yield _roundTripConnectionSnapshot(current);
    }
    yield* resolved.lobby.connectionEvents.stream.map(
      _roundTripConnectionSnapshot,
    );
  }

  @override
  Future<void> submitAction(
    String matchId,
    GameActionSubmission submission, {
    required String accessToken,
  }) async {
    final decodedSubmission = _roundTripSubmission(submission);
    final resolved = _requireActiveMatch(matchId, accessToken);
    final lobby = resolved.lobby;
    if (decodedSubmission.action.playerId != resolved.participant.playerId) {
      throw const RequestRejectedException('You can only act for your seat.');
    }
    // Acting is a sign of life: a returning player takes back the seat.
    _updateHeartbeat(lobby, resolved.participant);
    if (lobby.processedClientActionIds.contains(
      decodedSubmission.clientActionId,
    )) {
      return;
    }

    final latestRevision = lobby.latestMatchState?.revision;
    if (decodedSubmission.expectedRevision != null &&
        latestRevision != null &&
        latestRevision != decodedSubmission.expectedRevision) {
      throw const RequestRejectedException(
        'Stale match revision. Refresh and retry.',
      );
    }

    await lobby.runtime!.submitAction(matchId, decodedSubmission.action);
    lobby.processedClientActionIds.add(decodedSubmission.clientActionId);
  }

  @override
  Future<void> acknowledgeRoundSummary(
    String matchId,
    RoundSummaryAcknowledgement acknowledgement, {
    required String accessToken,
  }) async {
    final decodedAcknowledgement = _roundTripAcknowledgement(acknowledgement);
    final resolved = _requireActiveMatch(matchId, accessToken);
    final lobby = resolved.lobby;
    if (lobby.processedClientActionIds.contains(
      decodedAcknowledgement.clientActionId,
    )) {
      return;
    }

    final latestState = lobby.latestMatchState;
    if (latestState == null) {
      throw const RequestRejectedException('No match snapshot available yet.');
    }
    if (!latestState.roundAcknowledgementRequired) {
      return;
    }
    if (decodedAcknowledgement.expectedRevision != null &&
        decodedAcknowledgement.expectedRevision != latestState.revision) {
      throw const RequestRejectedException(
        'Stale match revision. Refresh and retry.',
      );
    }
    if (lobby.pendingRoundNumber != decodedAcknowledgement.roundNumber) {
      throw const RequestRejectedException(
        'Round acknowledgement does not match the active round.',
      );
    }

    lobby.pendingAcknowledgementPlayerIds.remove(resolved.participant.playerId);
    lobby.processedClientActionIds.add(decodedAcknowledgement.clientActionId);

    if (lobby.pendingAcknowledgementPlayerIds.isEmpty) {
      lobby.pendingRoundNumber = null;
      await lobby.runtime!.startNewRound(matchId);
      return;
    }

    _publishMatchState(lobby, latestState.snapshot);
  }

  @override
  Future<void> leaveMatch(String matchId, {required String accessToken}) async {
    final resolved = _requireActiveMatch(matchId, accessToken);
    final lobby = resolved.lobby;
    final participant = resolved.participant;
    participant
      ..isConnected = false
      ..hasLeft = true;
    _setMatchPlayerType(lobby, participant, PlayerType.automated);
    final seat = participant.seat;
    if (seat != null) {
      final seatState = lobby.seats[seat];
      if (seatState.playerId == participant.playerId) {
        seatState.isConnected = false;
      }
    }

    if (lobby.participantsByPlayerId.values.every((entry) => entry.hasLeft)) {
      await _closeLobby(lobby);
      return;
    }

    _emitLobby(lobby);
  }

  @override
  Future<void> setMatchAutomatedActionDelay(
    String matchId, {
    required String accessToken,
    required Duration delay,
  }) async {
    final resolved = _requireActiveMatch(matchId, accessToken);
    resolved.lobby.automatedActionDelay = delay;
    await resolved.lobby.runtime?.setAutomatedActionDelay(delay);
  }

  Future<void> sendMatchHeartbeat(
    String matchId, {
    required String accessToken,
  }) async {
    final resolved = _requireActiveMatch(matchId, accessToken);
    _updateHeartbeat(resolved.lobby, resolved.participant);
  }
}
