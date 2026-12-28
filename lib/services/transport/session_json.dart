import 'package:tichu/game/game_match.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/services/transport/game_json.dart';

/// The wire format of lobbies and matches (see `game_json.dart`).

// ── Matches ────────────────────────────────────────────────────────────────

Json connectionToJson(GameMatchConnectionSnapshot snapshot) => {
  'state': snapshot.state.name,
  'detail': snapshot.detail,
  'updatedAt': snapshot.updatedAt?.toIso8601String(),
};

Json matchViewToJson(GameMatchView view) => {
  'lobbyId': view.lobbyId,
  'matchId': view.matchId,
  'selfPlayerId': view.selfPlayerId,
  'selfSeat': view.selfSeat,
  'revision': view.revision,
  'roundAcknowledgementRequired': view.roundAcknowledgementRequired,
  'awaitingRoundAcknowledgement': view.awaitingRoundAcknowledgement,
  'seatTakenWhileOffline': view.seatTakenWhileOffline,
  'snapshot': playerSnapshotToJson(view.snapshot),
};

GameMatchView matchViewFromJson(Json json) => GameMatchView(
  lobbyId: json['lobbyId'] as String,
  matchId: json['matchId'] as String,
  selfPlayerId: json['selfPlayerId'] as String,
  selfSeat: (json['selfSeat'] as num).toInt(),
  revision: (json['revision'] as num).toInt(),
  roundAcknowledgementRequired:
      json['roundAcknowledgementRequired'] as bool? ?? false,
  awaitingRoundAcknowledgement: listFromJson(
    json['awaitingRoundAcknowledgement'],
    (id) => id! as String,
  ),
  seatTakenWhileOffline: json['seatTakenWhileOffline'] as bool? ?? false,
  snapshot: playerSnapshotFromJson(json['snapshot']),
);

Json submissionToJson(GameActionSubmission submission) => {
  'clientActionId': submission.clientActionId,
  'action': actionToJson(submission.action),
  'revision': ?submission.revision,
};

GameActionSubmission submissionFromJson(Json json) => GameActionSubmission(
  clientActionId: json['clientActionId'] as String,
  action: actionFromJson(json['action']),
  revision: (json['revision'] as num?)?.toInt(),
);

Json acknowledgementToJson(RoundSummaryAcknowledgement acknowledgement) => {
  'clientActionId': acknowledgement.clientActionId,
  'roundNumber': acknowledgement.roundNumber,
};

RoundSummaryAcknowledgement acknowledgementFromJson(Json json) =>
    RoundSummaryAcknowledgement(
      clientActionId: json['clientActionId'] as String,
      roundNumber: (json['roundNumber'] as num).toInt(),
    );

// ── Lobbies ────────────────────────────────────────────────────────────────

CreateGameLobbyRequest createRequestFromJson(Json json) =>
    CreateGameLobbyRequest(
      displayName: json['displayName'] as String,
      gameName: json['gameName'] as String? ?? '',
      targetScore: (json['targetScore'] as num).toInt(),
      visibility: _visibility(json),
    );

GameLobbyVisibility _visibility(Json json) => enumByName(
  GameLobbyVisibility.values,
  json['visibility'] ?? GameLobbyVisibility.public.name,
);

Json joinRequestToJson(JoinGameLobbyRequest request) => {
  'joinCode': request.joinCode,
  'displayName': request.displayName,
};

JoinGameLobbyRequest joinRequestFromJson(Json json) => JoinGameLobbyRequest(
  joinCode: json['joinCode'] as String,
  displayName: json['displayName'] as String,
);

Json sessionHandleToJson(GameSessionHandle handle) => {
  'lobbyId': handle.lobbyId,
  'playerId': handle.playerId,
  'accessToken': handle.accessToken,
  'seat': handle.seat,
  'matchId': handle.matchId,
};

GameSessionHandle sessionHandleFromJson(Json json) => GameSessionHandle(
  lobbyId: json['lobbyId'] as String,
  playerId: json['playerId'] as String,
  accessToken: json['accessToken'] as String,
  seat: (json['seat'] as num?)?.toInt(),
  matchId: json['matchId'] as String?,
);

Json lobbyToJson(GameLobbySnapshot lobby) => {
  'lobbyId': lobby.lobbyId,
  'joinCode': lobby.joinCode,
  'localPlayerId': lobby.localPlayerId,
  'hostPlayerId': lobby.hostPlayerId,
  'matchId': lobby.matchId,
  'gameName': lobby.gameName,
  'targetScore': lobby.targetScore,
  'state': lobby.state.name,
  'visibility': lobby.visibility.name,
  'canStart': lobby.canStart,
  'isLocalPlayerHost': lobby.isLocalPlayerHost,
  'seats': [
    for (final seat in lobby.seats)
      {
        'seat': seat.seat,
        'state': seat.state.name,
        'type': seat.type.name,
        'playerId': seat.playerId,
        'displayName': seat.displayName,
        'isConnected': seat.isConnected,
      },
  ],
};

GameLobbySnapshot lobbyFromJson(Json json) => GameLobbySnapshot(
  lobbyId: json['lobbyId'] as String,
  joinCode: json['joinCode'] as String?,
  localPlayerId: json['localPlayerId'] as String,
  hostPlayerId: json['hostPlayerId'] as String,
  matchId: json['matchId'] as String?,
  gameName: json['gameName'] as String? ?? '',
  targetScore: (json['targetScore'] as num).toInt(),
  state: enumByName(GameLobbyState.values, json['state']),
  visibility: _visibility(json),
  canStart: json['canStart'] as bool? ?? false,
  isLocalPlayerHost: json['isLocalPlayerHost'] as bool? ?? false,
  seats: listFromJson(json['seats'], (item) {
    final seat = item! as Map;
    return GameLobbySeatSnapshot(
      seat: (seat['seat'] as num).toInt(),
      state: enumByName(GameLobbySeatState.values, seat['state']),
      type: enumByName(PlayerType.values, seat['type']),
      playerId: seat['playerId'] as String?,
      displayName: seat['displayName'] as String?,
      isConnected: seat['isConnected'] as bool? ?? false,
    );
  }),
);

Json listEntryToJson(GameLobbyListEntry entry) => {
  'lobbyId': entry.lobbyId,
  'gameName': entry.gameName,
  'hostDisplayName': entry.hostDisplayName,
  'targetScore': entry.targetScore,
  'visibility': entry.visibility.name,
  'occupiedSeats': entry.occupiedSeats,
  'totalSeats': entry.totalSeats,
};

GameLobbyListEntry listEntryFromJson(Json json) => GameLobbyListEntry(
  lobbyId: json['lobbyId'] as String,
  gameName: json['gameName'] as String? ?? '',
  hostDisplayName: json['hostDisplayName'] as String,
  targetScore: (json['targetScore'] as num).toInt(),
  visibility: _visibility(json),
  occupiedSeats: (json['occupiedSeats'] as num).toInt(),
  totalSeats: (json['totalSeats'] as num?)?.toInt() ?? 4,
);
