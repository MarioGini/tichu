import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/engine_state.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_match.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/services/local/local_match_runtime.dart';
import 'package:tichu/services/local/table_authority.dart';
import 'package:tichu/services/request_rejected_exception.dart';

import 'local_table_fixtures.dart';

/// Fails the first match it creates.
class _FailingOnceEngine extends StaticMultiplayerEngine {
  var _failed = false;

  @override
  GameEngineState createGame({
    required String gameId,
    required List<GamePlayer> players,
    int targetScore = 1000,
  }) {
    if (!_failed) {
      _failed = true;
      throw StateError('engine down');
    }
    return super.createGame(
      gameId: gameId,
      players: players,
      targetScore: targetScore,
    );
  }
}

void main() {
  late StaticMultiplayerEngine engine;
  late TableAuthority service;

  TableAuthority authority(HeartbeatConfig heartbeat) => TableAuthority(
    runtimeFactory: () => LocalMatchRuntime(engine: engine),
    projectionEngine: engine,
    heartbeatConfig: heartbeat,
  );

  setUp(() {
    engine = StaticMultiplayerEngine();
    service = authority(HeartbeatConfig.disabled);
  });

  tearDown(() => service.dispose());

  Future<GameMatchView> viewOf(GameSessionHandle h) =>
      service.watchMatch(h.matchId!, accessToken: h.accessToken).first;

  test(
    'a returning player is not blocked by the bot move staged for them',
    () async {
      final handles = await createHumanTable(service);
      final host = handles.first;
      await service.leaveMatch(host.matchId!, accessToken: host.accessToken);
      // The bot stages the host's move (seat 0 leads).
      var view = await viewOf(handles[1]);
      for (
        var i = 0;
        i < 50 && view.snapshot.pendingOpponentPlayerId == null;
        i++
      ) {
        await pumpEventQueue();
        view = await viewOf(handles[1]);
      }
      expect(view.snapshot.pendingOpponentPlayerId, host.playerId);

      await service.sendMatchHeartbeat(
        host.matchId!,
        accessToken: host.accessToken,
      );
      await pumpEventQueue();
      final hostView = await viewOf(host);
      expect(hostView.snapshot.opponentAwaitingConfirmation, isFalse);
      await service.submitAction(
        host.matchId!,
        GameActionSubmission(
          clientActionId: 'back',
          action: PlayTurnAction(
            playerId: host.playerId,
            cards: [hostView.snapshot.hand.first],
          ),
        ),
        accessToken: host.accessToken,
      );
    },
  );

  test('a match closes once every human is gone for good', () async {
    service.dispose();
    service = authority(
      const HeartbeatConfig(
        timeout: Duration.zero,
        abandonAfter: Duration.zero,
      ),
    );
    final handles = await createHumanTable(service);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    service.sweepHeartbeats();
    await pumpEventQueue();
    await expectLater(
      viewOf(handles.first),
      throwsA(isA<RequestRejectedException>()),
    );
  });

  test(
    'a player offline at the start gets a bot from the first move',
    () async {
      service.dispose();
      service = authority(const HeartbeatConfig(timeout: Duration.zero));
      final host = await service.createLobby(
        const CreateGameLobbyRequest(displayName: 'Host'),
      );
      final guest = await service.joinLobby(
        JoinGameLobbyRequest(joinCode: host.lobbyId, displayName: 'Guest'),
      );
      for (final h in [host, guest]) {
        await service.setReadyState(
          h.lobbyId,
          accessToken: h.accessToken,
          isReady: true,
        );
      }
      for (final seat in const [1, 2, 3]) {
        if (seat == guest.seat) continue;
        await service.claimSeat(
          host.lobbyId,
          accessToken: host.accessToken,
          seat: seat,
          type: PlayerType.automated,
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
      service.sweepHeartbeats();
      await service.startMatch(host.lobbyId, accessToken: host.accessToken);
      final lobby = await service
          .watchLobby(host.lobbyId, accessToken: host.accessToken)
          .first;
      final view = await service
          .watchMatch(lobby.matchId!, accessToken: host.accessToken)
          .first;
      final guestPlayer = view.snapshot.players.firstWhere(
        (p) => p.id == guest.playerId,
      );
      expect(guestPlayer.type, PlayerType.automated);
    },
  );

  test('a failed start leaves the lobby startable', () async {
    engine = _FailingOnceEngine();
    service.dispose();
    service = authority(HeartbeatConfig.disabled);
    final host = await service.createLobby(
      const CreateGameLobbyRequest(displayName: 'Host'),
    );
    await service.setReadyState(
      host.lobbyId,
      accessToken: host.accessToken,
      isReady: true,
    );
    for (final seat in const [1, 2, 3]) {
      await service.claimSeat(
        host.lobbyId,
        accessToken: host.accessToken,
        seat: seat,
        type: PlayerType.automated,
      );
    }
    await expectLater(
      service.startMatch(host.lobbyId, accessToken: host.accessToken),
      throwsStateError,
    );
    await service.startMatch(host.lobbyId, accessToken: host.accessToken);
  });
}
