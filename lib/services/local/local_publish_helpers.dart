part of 'table_authority.dart';

/// Publishing state to watchers and the projection store.
extension _PublishHelpers on _LocalTableBase {
  void _handleBackendSnapshot(_LocalLobbyState lobby, GameSnapshot snapshot) {
    if (snapshot.scoreState.gameComplete) {
      lobby.state = GameLobbyState.finished;
      lobby.pendingRoundNumber = null;
      lobby.pendingAcknowledgementPlayerIds.clear();
      _emitLobby(lobby);
      _publishMatchState(lobby, snapshot);
      return;
    }

    if (snapshot.scoreState.roundComplete) {
      final roundNumber = snapshot.scoreState.roundNumber;
      if (lobby.pendingRoundNumber != roundNumber) {
        lobby.pendingRoundNumber = roundNumber;
        lobby.pendingAcknowledgementPlayerIds
          ..clear()
          ..addAll([
            for (final participant in lobby.participantsByPlayerId.values)
              if (_isPresent(participant)) participant.playerId,
          ]);
        if (lobby.pendingAcknowledgementPlayerIds.isEmpty) {
          // Nobody at the table to acknowledge: the bots play on. After
          // this round's end is published.
          unawaited(Future(() => _startNextRoundIfAcknowledged(lobby)));
        }
      }
    } else {
      lobby.pendingRoundNumber = null;
      lobby.pendingAcknowledgementPlayerIds.clear();
    }

    _publishMatchState(lobby, snapshot);
  }

  void _publishMatchState(_LocalLobbyState lobby, GameSnapshot snapshot) {
    final matchId = lobby.matchId;
    if (matchId == null) {
      throw StateError('Cannot publish match state without a matchId.');
    }

    final event = _LocalMatchState(
      matchId: matchId,
      snapshot: snapshot,
      revision: ++lobby.revision,
      awaitingRoundAcknowledgement: List.unmodifiable(
        lobby.pendingAcknowledgementPlayerIds,
      ),
    );
    lobby.latestMatchState = event;
    _noteMoves(lobby, event);
    lobby.matchEvents.add(event);
    unawaited(
      _projectionStore.replaceMatchViews(matchId, [
        for (final participant in lobby.participantsByPlayerId.values)
          _buildProjectedMatchView(lobby, participant, event),
      ]),
    );
  }

  /// Remembers since which revision each player's latest move is on the
  /// table (see [GameActionSubmission.revision]).
  void _noteMoves(_LocalLobbyState lobby, _LocalMatchState event) {
    final snapshot = event.snapshot;
    for (final participant in lobby.participantsByPlayerId.values) {
      final moveCount = (
        snapshot.scoreState.roundNumber,
        snapshot.roundLog
            .where(
              (entry) =>
                  snapshot.players[entry.seat].id == participant.playerId,
            )
            .length,
      );
      if (participant.moveCount == moveCount) continue;
      participant
        ..moveCount = moveCount
        ..movedAtRevision = event.revision;
    }
  }

  GameLobbySnapshot _buildLobbySnapshot(
    _LocalLobbyState lobby,
    String localPlayerId,
  ) => GameLobbySnapshot(
    lobbyId: lobby.lobbyId,
    joinCode: lobby.joinCode,
    localPlayerId: localPlayerId,
    hostPlayerId: lobby.hostPlayerId,
    matchId: lobby.matchId,
    gameName: lobby.gameName,
    targetScore: lobby.targetScore,
    state: lobby.state,
    visibility: lobby.visibility,
    canStart: _canStart(lobby),
    isLocalPlayerHost: localPlayerId == lobby.hostPlayerId,
    seats: [for (final seat in lobby.seats) seat.toSnapshot()],
  );

  GameMatchView _buildMatchView(
    _LocalLobbyState lobby,
    _LocalParticipant participant,
    _LocalMatchState event,
  ) {
    final seat = event.snapshot.players.indexWhere(
      (player) => player.id == participant.playerId,
    );
    return GameMatchView(
      lobbyId: lobby.lobbyId,
      matchId: event.matchId,
      selfPlayerId: participant.playerId,
      selfSeat: seat,
      revision: event.revision,
      roundAcknowledgementRequired: event.roundAcknowledgementRequired,
      awaitingRoundAcknowledgement: event.awaitingRoundAcknowledgement,
      seatTakenWhileOffline: participant.seatTakenWhileOffline,
      snapshot: event.snapshot.viewOf(seat),
    );
  }

  void _emitLobby(_LocalLobbyState lobby) {
    if (!lobby.lobbyEvents.isClosed) {
      lobby.lobbyEvents.add(null);
    }
    if (!_lobbyChanges.isClosed) _lobbyChanges.add(lobby.lobbyId);
    unawaited(
      _projectionStore.replaceLobbyViews(lobby.lobbyId, [
        for (final participant in lobby.participantsByPlayerId.values)
          _buildProjectedLobbyView(lobby, participant),
      ]),
    );
  }

  void _emitConnection(
    _LocalLobbyState lobby,
    GameMatchConnectionSnapshot snapshot,
  ) {
    lobby.lastConnectionSnapshot = snapshot;
    if (!lobby.connectionEvents.isClosed) {
      lobby.connectionEvents.add(snapshot);
    }

    final matchId = lobby.matchId;
    if (matchId != null) {
      unawaited(
        _projectionStore.replaceConnectionViews(matchId, [
          for (final participant in lobby.participantsByPlayerId.values)
            _buildProjectedConnectionView(lobby, participant, snapshot),
        ]),
      );
    }
  }

  ProjectedLobbyView _buildProjectedLobbyView(
    _LocalLobbyState lobby,
    _LocalParticipant participant,
  ) => ProjectedLobbyView(
    lobbyId: lobby.lobbyId,
    authUserId: participant.authUserId,
    accessToken: participant.accessToken,
    playerId: participant.playerId,
    payload: lobbyToJson(_buildLobbySnapshot(lobby, participant.playerId)),
  );

  ProjectedMatchView _buildProjectedMatchView(
    _LocalLobbyState lobby,
    _LocalParticipant participant,
    _LocalMatchState event,
  ) {
    final view = _buildMatchView(lobby, participant, event);
    return ProjectedMatchView(
      lobbyId: lobby.lobbyId,
      matchId: event.matchId,
      authUserId: participant.authUserId,
      accessToken: participant.accessToken,
      playerId: participant.playerId,
      revision: event.revision,
      payload: matchViewToJson(view),
    );
  }

  ProjectedConnectionView _buildProjectedConnectionView(
    _LocalLobbyState lobby,
    _LocalParticipant participant,
    GameMatchConnectionSnapshot snapshot,
  ) => ProjectedConnectionView(
    lobbyId: lobby.lobbyId,
    matchId: lobby.matchId!,
    authUserId: participant.authUserId,
    accessToken: participant.accessToken,
    playerId: participant.playerId,
    payload: connectionToJson(snapshot),
  );
}
