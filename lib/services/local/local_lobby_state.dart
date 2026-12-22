part of 'table_authority.dart';

class _LocalLobbyState {
  _LocalLobbyState({
    required this.lobbyId,
    required this.joinCode,
    required this.hostPlayerId,
    required this.gameName,
    required this.targetScore,
    required this.visibility,
    required this.participantsByAccessToken,
    required this.participantsByPlayerId,
    required this.seats,
  });

  final String lobbyId;
  String joinCode;
  String hostPlayerId;
  final String gameName;
  final int targetScore;
  final GameLobbyVisibility visibility;
  final Map<String, _LocalParticipant> participantsByAccessToken;
  final Map<String, _LocalParticipant> participantsByPlayerId;
  final List<_LocalSeatState> seats;
  final StreamController<void> lobbyEvents = StreamController<void>.broadcast();
  final StreamController<GameMatchConnectionSnapshot> connectionEvents =
      StreamController<GameMatchConnectionSnapshot>.broadcast();
  final StreamController<_LocalMatchState> matchEvents =
      StreamController<_LocalMatchState>.broadcast();

  GameLobbyState state = GameLobbyState.assembling;
  String? matchId;
  LocalMatchRuntime? runtime;
  StreamSubscription<GameSnapshot>? runtimeSubscription;
  GameMatchConnectionSnapshot? lastConnectionSnapshot =
      const GameMatchConnectionSnapshot(
        state: GameMatchConnectionState.connecting,
      );
  _LocalMatchState? latestMatchState;
  final Set<String> processedClientActionIds = <String>{};
  final Set<String> pendingAcknowledgementPlayerIds = <String>{};
  Duration automatedActionDelay = const Duration(seconds: 1);
  int revision = 0;
  int? pendingRoundNumber;

  Future<void> dispose() async {
    await runtimeSubscription?.cancel();
    runtimeSubscription = null;

    final activeMatchId = matchId;
    if (activeMatchId != null) {
      await runtime?.disposeGame(activeMatchId);
    }

    await lobbyEvents.close();
    await connectionEvents.close();
    await matchEvents.close();
  }
}

class _LocalParticipant {
  _LocalParticipant({
    required this.playerId,
    required this.authUserId,
    required this.accessToken,
    required this.displayName,
  });

  final String playerId;
  final String authUserId;
  final String accessToken;
  final String displayName;
  int? seat;
  bool isConnected = true;

  /// Left the running match (missed heartbeats do not count).
  bool hasLeft = false;

  /// See [GameMatchView.seatTakenWhileOffline].
  bool seatTakenWhileOffline = false;
  DateTime lastHeartbeatAt = DateTime.now();

  /// The round and how many plays and passes this player (or the bot in
  /// their seat) has made in it, as last published.
  (int round, int moves)? moveCount;

  /// The first revision that showed [moveCount].
  int movedAtRevision = 0;
}

class _LocalSeatState {
  _LocalSeatState({required this.seat});

  final int seat;
  GameLobbySeatState state = GameLobbySeatState.open;
  PlayerType type = PlayerType.human;
  String? playerId;
  String? displayName;
  bool isConnected = false;
  bool isBot = false;

  bool isOccupiedByDifferentParticipant(String targetPlayerId) =>
      state == GameLobbySeatState.occupied &&
      playerId != null &&
      playerId != targetPlayerId;

  void assignParticipant({
    required String playerId,
    required String displayName,
    required bool isConnected,
  }) {
    state = GameLobbySeatState.occupied;
    this.playerId = playerId;
    this.displayName = displayName;
    type = PlayerType.human;
    this.isConnected = isConnected;
    isBot = false;
  }

  void assignBot({required String playerId, required String displayName}) {
    state = GameLobbySeatState.occupied;
    this.playerId = playerId;
    this.displayName = displayName;
    type = PlayerType.automated;
    isConnected = true;
    isBot = true;
  }

  void clear() {
    state = GameLobbySeatState.open;
    type = PlayerType.human;
    playerId = null;
    displayName = null;
    isConnected = false;
    isBot = false;
  }

  GameLobbySeatSnapshot toSnapshot() => GameLobbySeatSnapshot(
    seat: seat,
    state: state,
    type: type,
    playerId: playerId,
    displayName: displayName,
    isConnected: isConnected,
  );
}

class _LocalMatchState {
  const _LocalMatchState({
    required this.matchId,
    required this.snapshot,
    required this.revision,
    required this.awaitingRoundAcknowledgement,
  });

  final String matchId;
  final GameSnapshot snapshot;
  final int revision;

  /// The players still to press "Start next round".
  final List<String> awaitingRoundAcknowledgement;

  bool get roundAcknowledgementRequired =>
      awaitingRoundAcknowledgement.isNotEmpty;
}
