part of 'table_authority.dart';

/// Lobby listing, seats, ready state and match start.
mixin _LocalLobbyApi on _LocalTableBase implements GameSessionService {
  @override
  Future<List<GameLobbyListEntry>> listGames() async => <GameLobbyListEntry>[
    for (final lobby in _lobbies.values)
      if (lobby.visibility == GameLobbyVisibility.public &&
          (lobby.state == GameLobbyState.assembling ||
              lobby.state == GameLobbyState.readyCheck))
        _listEntry(lobby),
  ];

  GameLobbyListEntry _listEntry(_LocalLobbyState lobby) => GameLobbyListEntry(
    lobbyId: lobby.lobbyId,
    gameName: lobby.gameName,
    hostDisplayName: _hostDisplayName(lobby),
    targetScore: lobby.targetScore,
    visibility: lobby.visibility,
    occupiedSeats: lobby.seats
        .where((s) => s.state == GameLobbySeatState.occupied)
        .length,
  );

  String _hostDisplayName(_LocalLobbyState lobby) {
    final host = lobby.participantsByPlayerId[lobby.hostPlayerId];
    return host?.displayName ?? 'Unknown';
  }

  @override
  Stream<GameLobbySnapshot> watchLobby(
    String lobbyId, {
    required String accessToken,
  }) async* {
    final lobby = _requireLobby(lobbyId);
    final participant = _requireParticipant(lobby, accessToken);
    yield _roundTripLobbySnapshot(
      _buildLobbySnapshot(lobby, participant.playerId),
    );
    yield* lobby.lobbyEvents.stream.map(
      (_) => _roundTripLobbySnapshot(
        _buildLobbySnapshot(lobby, participant.playerId),
      ),
    );
  }

  @override
  Future<void> claimSeat(
    String lobbyId, {
    required String accessToken,
    required int seat,
    PlayerType type = PlayerType.human,
    String? automatedDisplayName,
  }) async {
    final lobby = _requireLobby(lobbyId);
    final participant = _requireParticipant(lobby, accessToken);
    _ensureSeatIndex(lobby, seat);
    _ensureLobbyNotActive(lobby);

    if (type == PlayerType.automated) {
      if (participant.playerId != lobby.hostPlayerId) {
        throw const RequestRejectedException('Only the host can add bots.');
      }
      _claimAutomatedSeat(
        lobby,
        seat,
        automatedDisplayName ?? 'Bot ${seat + 1}',
      );
      _emitLobby(lobby);
      return;
    }

    _claimParticipantSeat(lobby, participant, seat: seat);
    _emitLobby(lobby);
  }

  @override
  Future<void> setReadyState(
    String lobbyId, {
    required String accessToken,
    required bool isReady,
  }) async {
    final lobby = _requireLobby(lobbyId);
    final participant = _requireParticipant(lobby, accessToken);
    participant.isReady = isReady;
    final seat = participant.seat;
    if (seat != null) {
      final seatState = lobby.seats[seat];
      if (seatState.playerId == participant.playerId) {
        seatState.isReady = isReady;
      }
    }
    _emitLobby(lobby);
  }

  @override
  Future<void> startMatch(String lobbyId, {required String accessToken}) async {
    final lobby = _requireLobby(lobbyId);
    final participant = _requireParticipant(lobby, accessToken);
    if (participant.playerId != lobby.hostPlayerId) {
      throw const RequestRejectedException(
        'Only the host can start the match.',
      );
    }
    if (!_canStart(lobby)) {
      throw const RequestRejectedException(
        'All seats must be occupied and ready before starting.',
      );
    }
    if (lobby.state == GameLobbyState.active) {
      throw const RequestRejectedException(
        'Match already started for this lobby.',
      );
    }
    // Set before the first await so a concurrent start is rejected.
    final stateBefore = lobby.state;
    lobby.state = GameLobbyState.active;

    final runtime = _runtimeFactory();
    final players = [
      for (final seatState in lobby.seats)
        GamePlayer(
          id: seatState.playerId!,
          name: seatState.displayName!,
          seat: seatState.seat,
          // A bot plays for whoever is already away.
          type: seatState.isConnected ? seatState.type : PlayerType.automated,
        ),
    ];
    late final String matchId;
    var created = false;
    try {
      matchId = await runtime.createGame(
        players,
        targetScore: lobby.targetScore,
      );
      created = true;
    } finally {
      if (!created) lobby.state = stateBefore;
    }

    lobby.runtime = runtime;
    lobby.matchId = matchId;
    lobby.runtimeSubscription = runtime
        .watchGameState(matchId)
        .listen((snapshot) => _handleBackendSnapshot(lobby, snapshot));
    await runtime.setAutomatedActionDelay(lobby.automatedActionDelay);
    _emitLobby(lobby);
    _emitConnection(
      lobby,
      const GameMatchConnectionSnapshot(state: GameMatchConnectionState.live),
    );
    await runtime.startGame(matchId);
    // Anyone who dropped while the match was being created.
    for (final p in lobby.participantsByPlayerId.values) {
      if (!p.isConnected) _setMatchPlayerType(lobby, p, PlayerType.automated);
    }
  }
}
