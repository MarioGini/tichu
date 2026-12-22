import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:meta/meta.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_match.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/record/uuid.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';
import 'package:tichu/services/local/local_match_runtime.dart';
import 'package:tichu/services/multiplayer/table_projection_store.dart';
import 'package:tichu/services/request_rejected_exception.dart';
import 'package:tichu/services/transport/dto/match_dto.dart' as match_dto;
import 'package:tichu/services/transport/dto/session_dto.dart' as session_dto;

part 'local_lobby_api.dart';
part 'local_lobby_helpers.dart';
part 'local_lobby_state.dart';
part 'local_match_api.dart';
part 'local_publish_helpers.dart';
part 'local_table_state.dart';

class HeartbeatConfig {
  const HeartbeatConfig({
    this.sweepInterval = const Duration(seconds: 10),
    this.timeout = const Duration(seconds: 30),
    this.abandonAfter = const Duration(minutes: 10),
    this.enabled = false,
  });

  final Duration sweepInterval;
  final Duration timeout;

  /// A running match closes once every human left or is silent this long.
  final Duration abandonAfter;
  final bool enabled;

  static const disabled = HeartbeatConfig();
}

/// A lobby as the device hosting it publishes it.
@immutable
class HostedLobbyInfo {
  const HostedLobbyInfo({
    required this.joinCode,
    required this.state,
    required this.listing,
    required this.authUserIds,
  });

  final String joinCode;
  final GameLobbyState state;

  /// The open games list entry.
  final GameLobbyListEntry listing;

  /// The auth user ids of everyone in the lobby.
  final Set<String> authUserIds;
}

/// Owns lobbies and matches, in the app (offline) and on the authority
/// server alike; every call may come from an untrusted client.
class TableAuthority extends _LocalTableBase
    with _LocalLobbyApi, _LocalMatchApi
    implements GameSessionService {
  TableAuthority({
    required super.runtimeFactory,
    super.projectionEngine,
    super.projectionStore,
    super.heartbeatConfig,
  });

  @override
  Future<GameSessionHandle> createLobby(CreateGameLobbyRequest request) =>
      createLobbyForAuthUser(request);

  Future<GameSessionHandle> createLobbyForAuthUser(
    CreateGameLobbyRequest request, {
    String? authUserId,
  }) async {
    final decodedRequest = _roundTripCreateLobbyRequest(request);
    // Unique across devices: a peer-hosted game is addressed by its id.
    final lobbyId = generateUuidV4();
    final joinCode = _generateJoinCode();
    final participant = _createParticipant(
      displayName: decodedRequest.displayName,
      authUserId: authUserId,
    );
    final lobby = _LocalLobbyState(
      lobbyId: lobbyId,
      joinCode: joinCode,
      hostPlayerId: participant.playerId,
      gameName: decodedRequest.gameName,
      targetScore: decodedRequest.targetScore,
      visibility: decodedRequest.visibility,
      participantsByAccessToken: {participant.accessToken: participant},
      participantsByPlayerId: {participant.playerId: participant},
      seats: List<_LocalSeatState>.generate(
        4,
        (index) => _LocalSeatState(seat: index),
      ),
    );

    _lobbies[lobbyId] = lobby;
    _lobbyIdByJoinCode[joinCode] = lobbyId;

    _claimParticipantSeat(lobby, participant, seat: _firstOpenSeat(lobby)!);

    _emitLobby(lobby);
    return _roundTripSessionHandle(
      GameSessionHandle(
        lobbyId: lobbyId,
        playerId: participant.playerId,
        accessToken: participant.accessToken,
        seat: participant.seat,
      ),
    );
  }

  @override
  Future<GameSessionHandle> joinLobby(JoinGameLobbyRequest request) =>
      joinLobbyForAuthUser(request);

  Future<GameSessionHandle> joinLobbyForAuthUser(
    JoinGameLobbyRequest request, {
    String? authUserId,
  }) async {
    final decodedRequest = _roundTripJoinLobbyRequest(request);
    // Public lobbies are also joinable by id, from the open games list.
    final lobbyId =
        _lobbyIdByJoinCode[decodedRequest.joinCode] ??
        (_lobbies[decodedRequest.joinCode]?.visibility ==
                GameLobbyVisibility.public
            ? decodedRequest.joinCode
            : null);
    if (lobbyId == null) {
      throw RequestRejectedException(
        'Unknown join code: ${decodedRequest.joinCode}',
      );
    }
    final lobby = _requireLobby(lobbyId);
    if (lobby.state == GameLobbyState.closed) {
      throw const RequestRejectedException('Lobby is closed.');
    }

    final participant = _findParticipantByAuthUserId(lobby, authUserId);
    if (participant != null) {
      _markParticipantConnected(lobby, participant);
      _emitLobby(lobby);
      return _roundTripSessionHandle(
        GameSessionHandle(
          lobbyId: lobby.lobbyId,
          playerId: participant.playerId,
          accessToken: participant.accessToken,
          seat: participant.seat,
          matchId: lobby.matchId,
        ),
      );
    }

    if (lobby.state == GameLobbyState.active) {
      throw const RequestRejectedException('The match has already started.');
    }
    final seat = _firstOpenSeat(lobby);
    if (seat == null) {
      throw const RequestRejectedException('The lobby is full.');
    }
    final newParticipant = _createParticipant(
      displayName: decodedRequest.displayName,
      authUserId: authUserId,
    );
    lobby.participantsByAccessToken[newParticipant.accessToken] =
        newParticipant;
    lobby.participantsByPlayerId[newParticipant.playerId] = newParticipant;
    _claimParticipantSeat(lobby, newParticipant, seat: seat);

    _emitLobby(lobby);
    return _roundTripSessionHandle(
      GameSessionHandle(
        lobbyId: lobby.lobbyId,
        playerId: newParticipant.playerId,
        accessToken: newParticipant.accessToken,
        seat: newParticipant.seat,
        matchId: lobby.matchId,
      ),
    );
  }

  @override
  Future<void> leaveLobby(String lobbyId, {required String accessToken}) async {
    final lobby = _requireLobby(lobbyId);
    final participant = _requireParticipant(lobby, accessToken);
    if (lobby.matchId != null) {
      await leaveMatch(lobby.matchId!, accessToken: accessToken);
      return;
    }

    _removeParticipantFromLobby(lobby, participant);
    if (lobby.participantsByAccessToken.isEmpty) {
      await _closeLobby(lobby);
      return;
    }

    if (lobby.hostPlayerId == participant.playerId) {
      lobby.hostPlayerId = lobby.participantsByPlayerId.values.first.playerId;
    }
    _emitLobby(lobby);
  }

  @override
  Future<void> sendHeartbeat(
    String lobbyId, {
    required String accessToken,
  }) async {
    final lobby = _requireLobby(lobbyId);
    final participant = _requireParticipant(lobby, accessToken);
    _updateHeartbeat(lobby, participant);
  }

  @override
  void sweepHeartbeats() {
    final now = DateTime.now();
    final lastSweepAt = _lastSweepAt;
    _lastSweepAt = now;
    if (lastSweepAt != null &&
        now.difference(lastSweepAt) > _heartbeatConfig.sweepInterval * 2) {
      // This device was paused (a phone froze the app in the background):
      // the heartbeats sent meanwhile were lost, not missing. Count
      // everyone's silence from now instead of giving their seats to bots.
      for (final lobby in _lobbies.values) {
        for (final participant in lobby.participantsByPlayerId.values) {
          participant.lastHeartbeatAt = now;
        }
      }
      return;
    }
    for (final lobby in _lobbies.values.toList()) {
      var changed = false;
      for (final participant in lobby.participantsByPlayerId.values) {
        if (!participant.isConnected) continue;
        final seat = participant.seat;
        if (seat != null && lobby.seats[seat].isBot) continue;
        if (now.difference(participant.lastHeartbeatAt) >
            _heartbeatConfig.timeout) {
          participant.isConnected = false;
          if (seat != null) {
            final seatState = lobby.seats[seat];
            if (seatState.playerId == participant.playerId) {
              seatState.isConnected = false;
            }
          }
          if (lobby.matchId != null) participant.seatTakenWhileOffline = true;
          _setMatchPlayerType(lobby, participant, PlayerType.automated);
          changed = true;
        }
      }
      if (lobby.matchId != null && _everyoneGone(lobby, now)) {
        unawaited(_closeLobby(lobby));
        continue;
      }
      if (changed) {
        _emitLobby(lobby);
        // Nor for a player whose seat a bot now plays.
        unawaited(_startNextRoundIfAcknowledged(lobby));
      }
    }
  }

  /// What a device hosting [lobbyId] publishes about it, or null once the
  /// lobby is closed.
  HostedLobbyInfo? hostedLobbyInfo(String lobbyId) {
    final lobby = _lobbies[lobbyId];
    if (lobby == null) return null;
    return HostedLobbyInfo(
      joinCode: lobby.joinCode,
      state: lobby.state,
      listing: _listEntry(lobby),
      authUserIds: {
        for (final participant in lobby.participantsByPlayerId.values)
          participant.authUserId,
      },
    );
  }

  /// The id of each lobby that changed or closed, as it happens: its
  /// listing may be out of date.
  Stream<String> get lobbyChanges => _lobbyChanges.stream;

  /// Gives [lobbyId] a new join code (another device holds the old one)
  /// and returns it.
  String changeJoinCode(String lobbyId) {
    final lobby = _requireLobby(lobbyId);
    _lobbyIdByJoinCode.remove(lobby.joinCode);
    lobby.joinCode = _generateJoinCode();
    _lobbyIdByJoinCode[lobby.joinCode] = lobbyId;
    _emitLobby(lobby);
    return lobby.joinCode;
  }

  /// Closes [lobbyId] for everyone in it.
  Future<void> closeLobby(String lobbyId) =>
      _closeLobby(_requireLobby(lobbyId));

  /// Whether [joinCode] belongs to a lobby of this authority.
  bool hasJoinCode(String joinCode) => _lobbyIdByJoinCode.containsKey(joinCode);
}
