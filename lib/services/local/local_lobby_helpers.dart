part of 'table_authority.dart';

/// Lobby, seat and participant bookkeeping.
extension _LobbyHelpers on _LocalTableBase {
  void _updateHeartbeat(_LocalLobbyState lobby, _LocalParticipant participant) {
    participant.lastHeartbeatAt = DateTime.now();
    if (!participant.isConnected) {
      _markParticipantConnected(lobby, participant);
      _emitLobby(lobby);
    }
  }

  _LocalParticipant _createParticipant({
    required String displayName,
    String? authUserId,
  }) {
    final playerId = 'local-player-${_nextPlayerId++}';
    return _LocalParticipant(
      playerId: playerId,
      authUserId: authUserId ?? playerId,
      // A bearer credential: remote players send it with every request.
      accessToken: generateUuidV4(),
      displayName: displayName,
    );
  }

  String _generateJoinCode() {
    String code;
    do {
      code = (_random.nextInt(90000) + 10000).toString();
    } while (_lobbyIdByJoinCode.containsKey(code));
    return code;
  }

  /// First open seat, on [team] (0 = even seats, 1 = odd) when it has one.
  int? _firstOpenSeat(_LocalLobbyState lobby, int? team) {
    final teamSeats = switch (team) {
      0 => const [0, 2, 1, 3],
      1 => const [1, 3, 0, 2],
      _ => const [0, 1, 2, 3],
    };
    for (final seatIndex in teamSeats) {
      if (lobby.seats[seatIndex].state == GameLobbySeatState.open) {
        return seatIndex;
      }
    }
    return null;
  }

  _LocalParticipant? _findParticipantByAuthUserId(
    _LocalLobbyState lobby,
    String? authUserId,
  ) {
    if (authUserId == null || authUserId.isEmpty) {
      return null;
    }
    for (final participant in lobby.participantsByPlayerId.values) {
      if (participant.authUserId == authUserId) {
        return participant;
      }
    }
    return null;
  }

  void _markParticipantConnected(
    _LocalLobbyState lobby,
    _LocalParticipant participant,
  ) {
    participant.isConnected = true;
    participant.hasLeft = false;
    final seat = participant.seat;
    if (seat != null) {
      final seatState = lobby.seats[seat];
      if (seatState.playerId == participant.playerId) {
        seatState.isConnected = true;
      }
    }
    _setMatchPlayerType(lobby, participant, PlayerType.human);
  }

  /// Every human left the match or has been silent past `abandonAfter`.
  bool _everyoneGone(_LocalLobbyState lobby, DateTime now) =>
      lobby.participantsByPlayerId.values.every(
        (p) =>
            p.hasLeft ||
            (!p.isConnected &&
                now.difference(p.lastHeartbeatAt) >
                    _heartbeatConfig.abandonAfter),
      );

  /// Whether [participant] is at the table: not left, and not replaced by
  /// a bot after missing heartbeats.
  bool _isPresent(_LocalParticipant participant) =>
      !participant.hasLeft && participant.isConnected;

  /// Starts the next round once everyone still at the table acknowledged
  /// the round summary: a player who left, or whose seat a bot plays, is
  /// not waited for. True when it started the round.
  Future<bool> _startNextRoundIfAcknowledged(_LocalLobbyState lobby) async {
    if (lobby.pendingRoundNumber == null) return false;
    lobby.pendingAcknowledgementPlayerIds.removeWhere((playerId) {
      final participant = lobby.participantsByPlayerId[playerId];
      return participant == null || !_isPresent(participant);
    });
    if (lobby.pendingAcknowledgementPlayerIds.isNotEmpty) return false;
    lobby.pendingRoundNumber = null;
    await lobby.runtime!.startNewRound(lobby.matchId!);
    return true;
  }

  /// In a running match, a bot plays the seat of a human who is away.
  void _setMatchPlayerType(
    _LocalLobbyState lobby,
    _LocalParticipant participant,
    PlayerType type,
  ) {
    final runtime = lobby.runtime;
    final matchId = lobby.matchId;
    if (runtime == null || matchId == null) return;
    unawaited(runtime.setPlayerType(matchId, participant.playerId, type));
  }

  _LocalLobbyState _requireLobby(String lobbyId) {
    final lobby = _lobbies[lobbyId];
    if (lobby == null) {
      throw RequestRejectedException('Unknown lobbyId: $lobbyId');
    }
    return lobby;
  }

  _LocalParticipant _requireParticipant(
    _LocalLobbyState lobby,
    String accessToken,
  ) {
    final participant = lobby.participantsByAccessToken[accessToken];
    if (participant == null) {
      throw RequestRejectedException(
        'Unknown access token for lobby ${lobby.lobbyId}.',
      );
    }
    return participant;
  }

  ({_LocalLobbyState lobby, _LocalParticipant participant}) _requireActiveMatch(
    String matchId,
    String accessToken,
  ) {
    final lobby = _lobbies.values.firstWhere(
      (entry) => entry.matchId == matchId,
      orElse: () => throw RequestRejectedException('Unknown matchId: $matchId'),
    );
    final participant = _requireParticipant(lobby, accessToken);
    if (lobby.runtime == null) {
      throw const RequestRejectedException('Match is not active.');
    }
    return (lobby: lobby, participant: participant);
  }

  void _ensureSeatIndex(_LocalLobbyState lobby, int seat) {
    if (seat < 0 || seat >= lobby.seats.length) {
      throw RequestRejectedException('Seat $seat does not exist.');
    }
  }

  void _ensureLobbyNotActive(_LocalLobbyState lobby) {
    if (lobby.state == GameLobbyState.active) {
      throw const RequestRejectedException(
        'Cannot change seats after the match has started.',
      );
    }
  }

  void _claimParticipantSeat(
    _LocalLobbyState lobby,
    _LocalParticipant participant, {
    required int seat,
  }) {
    final targetSeat = lobby.seats[seat];
    if (targetSeat.isOccupiedByDifferentParticipant(participant.playerId)) {
      throw RequestRejectedException('Seat $seat is already occupied.');
    }

    final previousSeat = participant.seat;
    if (previousSeat != null && previousSeat != seat) {
      lobby.seats[previousSeat].clear();
    }

    participant.seat = seat;
    targetSeat.assignParticipant(
      playerId: participant.playerId,
      displayName: participant.displayName,
      isReady: participant.isReady,
      isConnected: participant.isConnected,
    );
  }

  void _claimAutomatedSeat(
    _LocalLobbyState lobby,
    int seat,
    String displayName,
  ) {
    final targetSeat = lobby.seats[seat];
    if (targetSeat.state == GameLobbySeatState.occupied && !targetSeat.isBot) {
      throw RequestRejectedException(
        'Seat $seat is already occupied by a player.',
      );
    }

    targetSeat.assignBot(
      playerId: 'local-bot-${lobby.lobbyId}-$seat',
      displayName: displayName,
    );
  }

  bool _canStart(_LocalLobbyState lobby) {
    final allSeatsOccupied = lobby.seats.every(
      (seat) => seat.state == GameLobbySeatState.occupied,
    );
    final participantsReady = lobby.participantsByPlayerId.values.every(
      (participant) => participant.isReady && participant.seat != null,
    );
    return allSeatsOccupied && participantsReady;
  }

  void _removeParticipantFromLobby(
    _LocalLobbyState lobby,
    _LocalParticipant participant,
  ) {
    final seat = participant.seat;
    if (seat != null) {
      final seatState = lobby.seats[seat];
      if (seatState.playerId == participant.playerId) {
        seatState.clear();
      }
    }
    lobby.participantsByAccessToken.remove(participant.accessToken);
    lobby.participantsByPlayerId.remove(participant.playerId);
  }

  Future<void> _closeLobby(_LocalLobbyState lobby) async {
    _emitConnection(
      lobby,
      const GameMatchConnectionSnapshot(state: GameMatchConnectionState.closed),
    );
    _lobbies.remove(lobby.lobbyId);
    _lobbyIdByJoinCode.remove(lobby.joinCode);
    await _projectionStore.deleteLobbyState(
      lobby.lobbyId,
      matchId: lobby.matchId,
    );
    await lobby.dispose();
  }
}
