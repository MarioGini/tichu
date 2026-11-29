import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/services/local/local_table_service.dart';

void main() {
  group('Game listing', () {
    late LocalGameTableService service;

    setUp(() {
      service = LocalGameTableService();
    });

    test('returns assembling public lobbies', () async {
      await service.createLobby(
        const CreateGameLobbyRequest(
          displayName: 'Host A',
          gameName: 'Fun Game',
        ),
      );

      final games = await service.listGames();
      expect(games, hasLength(1));
      expect(games.single.gameName, 'Fun Game');
      expect(games.single.hostDisplayName, 'Host A');
      expect(games.single.occupiedSeats, 1);
      expect(games.single.totalSeats, 4);
    });

    test('excludes active and finished lobbies', () async {
      final handle = await service.createLobby(
        const CreateGameLobbyRequest(
          displayName: 'Host',
          gameName: 'Will Start',
          preferredTeam: 0,
        ),
      );
      await service.setReadyState(
        handle.lobbyId,
        accessToken: handle.accessToken,
        isReady: true,
      );
      for (var seat = 0; seat < 4; seat++) {
        final lobby = await service
            .watchLobby(handle.lobbyId, accessToken: handle.accessToken)
            .first;
        if (lobby.seats[seat].state == GameLobbySeatState.open) {
          await service.claimSeat(
            handle.lobbyId,
            accessToken: handle.accessToken,
            seat: seat,
            type: PlayerType.automated,
            automatedDisplayName: 'Bot ${seat + 1}',
          );
        }
      }
      await service.startMatch(handle.lobbyId, accessToken: handle.accessToken);

      final games = await service.listGames();
      expect(games, isEmpty);
    });

    test('joining by lobbyId works for public games', () async {
      final hostHandle = await service.createLobby(
        const CreateGameLobbyRequest(
          displayName: 'Host',
          gameName: 'Open Game',
        ),
      );

      final joinHandle = await service.joinLobby(
        JoinGameLobbyRequest(
          joinCode: hostHandle.lobbyId,
          displayName: 'Joiner',
        ),
      );

      expect(joinHandle.lobbyId, hostHandle.lobbyId);
    });

    test('reports occupied seat count correctly', () async {
      final handle = await service.createLobby(
        const CreateGameLobbyRequest(
          displayName: 'Host',
          gameName: 'Filling Up',
          preferredTeam: 0,
        ),
      );
      await service.claimSeat(
        handle.lobbyId,
        accessToken: handle.accessToken,
        seat: 1,
        type: PlayerType.automated,
        automatedDisplayName: 'Bot',
      );

      final games = await service.listGames();
      final game = games.single;
      expect(game.occupiedSeats, 2);
    });
  });
}
