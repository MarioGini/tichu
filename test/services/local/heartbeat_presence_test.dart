import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/services/local/table_authority.dart';

import '../../utils/test_bots.dart';

void main() {
  group('Heartbeat presence', () {
    late TableAuthority service;

    setUp(() {
      service = TableAuthority(
        runtimeFactory: testRuntime,
        heartbeatConfig: const HeartbeatConfig(timeout: Duration.zero),
      );
    });

    test('sweep marks participant disconnected after timeout', () async {
      final handle = await service.createLobby(
        const CreateGameLobbyRequest(displayName: 'Host'),
      );

      service.sweepHeartbeats();

      final lobby = await service
          .watchLobby(handle.lobbyId, accessToken: handle.accessToken)
          .first;
      final seat = lobby.seats.firstWhere((s) => s.playerId == handle.playerId);
      expect(seat.isConnected, isFalse);
    });

    test('disconnected participant reconnects on heartbeat', () async {
      final handle = await service.createLobby(
        const CreateGameLobbyRequest(displayName: 'Host'),
      );

      service.sweepHeartbeats();

      await service.sendHeartbeat(
        handle.lobbyId,
        accessToken: handle.accessToken,
      );

      final lobby = await service
          .watchLobby(handle.lobbyId, accessToken: handle.accessToken)
          .first;
      expect(
        lobby.seats
            .firstWhere((s) => s.playerId == handle.playerId)
            .isConnected,
        isTrue,
      );
    });

    test('a sweep after the device was paused disconnects nobody', () async {
      final paused = TableAuthority(
        runtimeFactory: testRuntime,
        heartbeatConfig: const HeartbeatConfig(
          sweepInterval: Duration(milliseconds: 50),
          timeout: Duration(milliseconds: 150),
        ),
      );
      final handle = await paused.createLobby(
        const CreateGameLobbyRequest(displayName: 'Host'),
      );
      Future<bool> connected() async {
        final lobby = await paused
            .watchLobby(handle.lobbyId, accessToken: handle.accessToken)
            .first;
        return lobby.seats[handle.seat!].isConnected;
      }

      paused.sweepHeartbeats();
      // Frozen past the timeout: no sweep ran and no heartbeat got through.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      paused.sweepHeartbeats();
      expect(await connected(), isTrue);

      // Still silent once the sweeps run on time again.
      for (var i = 0; i < 6; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
        paused.sweepHeartbeats();
      }
      expect(await connected(), isFalse);
    });

    test('bot seats are not affected by sweep', () async {
      final handle = await service.createLobby(
        const CreateGameLobbyRequest(displayName: 'Host'),
      );

      await service.claimSeat(
        handle.lobbyId,
        accessToken: handle.accessToken,
        seat: 1,
        type: PlayerType.automated,
        automatedDisplayName: 'Bot A',
      );

      service.sweepHeartbeats();

      final lobby = await service
          .watchLobby(handle.lobbyId, accessToken: handle.accessToken)
          .first;
      expect(lobby.seats[1].isConnected, isTrue);
    });
  });
}
