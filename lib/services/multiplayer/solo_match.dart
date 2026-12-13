import 'package:tichu/game/bot_names.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/services/multiplayer/multiplayer_backend.dart';

/// Creates a private lobby, seats the local player, fills the other three
/// seats with bots and starts the match.
///
/// Returns a session handle with `seat` and `matchId` set, ready to be passed
/// straight to the game screen.
Future<GameSessionHandle> startSoloMatch(
  MultiplayerBackend backend, {
  required String displayName,
  int targetScore = 1000,
}) async {
  final service = backend.sessionService;
  final handle = await service.createLobby(
    CreateGameLobbyRequest(
      displayName: displayName,
      gameName: '$displayName vs Bots',
      targetScore: targetScore,
      visibility: GameLobbyVisibility.private,
    ),
  );

  final lobby = await service
      .watchLobby(handle.lobbyId, accessToken: handle.accessToken)
      .first;
  final taken = [for (final seat in lobby.seats) seat.displayName];
  for (final seat in lobby.seats) {
    if (seat.state == GameLobbySeatState.open) {
      final name = nextBotName(taken);
      taken.add(name);
      await service.claimSeat(
        handle.lobbyId,
        accessToken: handle.accessToken,
        seat: seat.seat,
        type: PlayerType.automated,
        automatedDisplayName: name,
      );
    }
  }

  await service.startMatch(handle.lobbyId, accessToken: handle.accessToken);
  final active = await service
      .watchLobby(handle.lobbyId, accessToken: handle.accessToken)
      .firstWhere((s) => s.matchId != null);
  return handle.copyWith(
    seat: _localSeat(active, handle.playerId)?.seat,
    matchId: active.matchId,
  );
}

GameLobbySeatSnapshot? _localSeat(GameLobbySnapshot lobby, String playerId) {
  for (final seat in lobby.seats) {
    if (seat.playerId == playerId) return seat;
  }
  return null;
}
