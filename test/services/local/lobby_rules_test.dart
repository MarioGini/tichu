import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_match.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/services/local/table_authority.dart';
import 'package:tichu/services/request_rejected_exception.dart';

void main() {
  late TableAuthority service;

  setUp(() {
    service = TableAuthority();
  });

  tearDown(() => service.dispose());

  Future<GameSessionHandle> host({
    GameLobbyVisibility visibility = GameLobbyVisibility.public,
  }) => service.createLobby(
    CreateGameLobbyRequest(
      displayName: 'Host',
      gameName: 'Table',
      visibility: visibility,
    ),
  );

  Future<GameLobbySnapshot> lobbyOf(GameSessionHandle handle) =>
      service.watchLobby(handle.lobbyId, accessToken: handle.accessToken).first;

  Future<String> joinCodeOf(GameSessionHandle handle) async =>
      (await lobbyOf(handle)).joinCode!;

  Future<GameSessionHandle> join(String code, {String? authUserId}) =>
      service.joinLobbyForAuthUser(
        JoinGameLobbyRequest(joinCode: code, displayName: 'Guest'),
        authUserId: authUserId,
      );

  Future<void> addBot(GameSessionHandle handle, int seat) => service.claimSeat(
    handle.lobbyId,
    accessToken: handle.accessToken,
    seat: seat,
    type: PlayerType.automated,
    automatedDisplayName: 'Bot $seat',
  );

  Future<void> ready(GameSessionHandle handle) => service.setReadyState(
    handle.lobbyId,
    accessToken: handle.accessToken,
    isReady: true,
  );

  group('private lobbies', () {
    test('are not listed', () async {
      await host(visibility: GameLobbyVisibility.private);
      expect(await service.listGames(), isEmpty);
    });

    test('cannot be joined by lobby id, only by join code', () async {
      final h = await host(visibility: GameLobbyVisibility.private);
      await expectLater(
        join(h.lobbyId),
        throwsA(isA<RequestRejectedException>()),
      );
      final guest = await join(await joinCodeOf(h));
      expect(guest.lobbyId, h.lobbyId);
    });
  });

  group('seats', () {
    test('everyone gets a seat on create and join', () async {
      final h = await host();
      final guest = await join(h.lobbyId);
      expect(h.seat, isNotNull);
      expect(guest.seat, isNotNull);
      expect(guest.seat, isNot(h.seat));
    });

    test('a full lobby rejects new players', () async {
      final h = await host();
      for (var i = 0; i < 3; i++) {
        await join(h.lobbyId);
      }
      await expectLater(
        join(h.lobbyId),
        throwsA(isA<RequestRejectedException>()),
      );
    });

    test('only the host adds bots', () async {
      final h = await host();
      final guest = await join(h.lobbyId);
      final openSeat = (await lobbyOf(h)).seats
          .firstWhere((s) => s.state == GameLobbySeatState.open)
          .seat;
      await expectLater(
        addBot(guest, openSeat),
        throwsA(isA<RequestRejectedException>()),
      );
    });

    test('a player never turns their own seat into a bot seat', () async {
      final h = await host();
      await expectLater(
        service.claimSeat(
          h.lobbyId,
          accessToken: h.accessToken,
          seat: h.seat!,
          type: PlayerType.automated,
        ),
        throwsA(isA<RequestRejectedException>()),
      );
      final seat = (await lobbyOf(h)).seats[h.seat!];
      expect(seat.type, PlayerType.human);
      expect(seat.playerId, h.playerId);
    });

    test('an out-of-range seat is a rejected request', () async {
      final h = await host();
      await expectLater(
        service.claimSeat(h.lobbyId, accessToken: h.accessToken, seat: 7),
        throwsA(isA<RequestRejectedException>()),
      );
    });
  });

  group('match start', () {
    Future<GameSessionHandle> fullTable() async {
      final h = await host();
      for (final seat in (await lobbyOf(h)).seats) {
        if (seat.state == GameLobbySeatState.open) await addBot(h, seat.seat);
      }
      await ready(h);
      return h;
    }

    test('a second start while the first runs is rejected', () async {
      final h = await fullTable();
      final first = service.startMatch(h.lobbyId, accessToken: h.accessToken);
      final second = expectLater(
        service.startMatch(h.lobbyId, accessToken: h.accessToken),
        throwsA(isA<RequestRejectedException>()),
      );
      await first;
      await second;
    });

    test('new players cannot join a running match', () async {
      final h = await fullTable();
      await service.startMatch(h.lobbyId, accessToken: h.accessToken);
      await expectLater(
        join(h.lobbyId),
        throwsA(isA<RequestRejectedException>()),
      );
    });
  });

  group('two humans in a match', () {
    late GameSessionHandle a;
    late GameSessionHandle b;

    setUp(() async {
      service.dispose();
      service = TableAuthority(
        heartbeatConfig: const HeartbeatConfig(timeout: Duration.zero),
      );
      a = await service.createLobbyForAuthUser(
        const CreateGameLobbyRequest(displayName: 'A', gameName: 'Table'),
        authUserId: 'user-a',
      );
      b = await join(a.lobbyId, authUserId: 'user-b');
      for (final seat in (await lobbyOf(a)).seats) {
        if (seat.state == GameLobbySeatState.open) await addBot(a, seat.seat);
      }
      await ready(a);
      await ready(b);
      await service.startMatch(a.lobbyId, accessToken: a.accessToken);
    });

    test('one leaving does not close the match for the other', () async {
      final matchId = (await lobbyOf(a)).matchId!;
      // No heartbeats arrive, so the sweep marks everyone disconnected.
      await Future<void>.delayed(const Duration(milliseconds: 5));
      service.sweepHeartbeats();
      await service.leaveMatch(matchId, accessToken: a.accessToken);

      final view = await service
          .watchMatch(matchId, accessToken: b.accessToken)
          .first;
      expect(view.matchId, matchId);
    });

    Future<PlayerType> typeOf(GameSessionHandle player) async {
      final matchId = (await lobbyOf(b)).matchId!;
      final view = await service
          .watchMatch(matchId, accessToken: b.accessToken)
          .first;
      return view.snapshot.players
          .firstWhere((p) => p.id == player.playerId)
          .type;
    }

    test(
      'a bot plays for a player who went offline until they return',
      () async {
        final matchId = (await lobbyOf(a)).matchId!;
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await service.sendMatchHeartbeat(matchId, accessToken: b.accessToken);
        service.sweepHeartbeats();
        await pumpEventQueue();
        expect(await typeOf(a), PlayerType.automated);

        await service.sendMatchHeartbeat(matchId, accessToken: a.accessToken);
        await pumpEventQueue();
        expect(await typeOf(a), PlayerType.human);
      },
    );

    test('a bot takes the seat of a player who left', () async {
      final matchId = (await lobbyOf(a)).matchId!;
      await service.leaveMatch(matchId, accessToken: a.accessToken);
      expect(await typeOf(a), PlayerType.automated);
    });

    test('a player cannot act for another seat', () async {
      final matchId = (await lobbyOf(a)).matchId!;
      await expectLater(
        service.submitAction(
          matchId,
          GameActionSubmission(
            clientActionId: 'x',
            action: GrandTichuDecisionAction(playerId: b.playerId, call: true),
          ),
          accessToken: a.accessToken,
        ),
        throwsA(isA<RequestRejectedException>()),
      );
    });

    test('rejoining keeps the seat of the running match', () async {
      final seatBefore = b.seat;
      final otherTeam = (seatBefore! + 1) % 2;
      final rejoined = await service.joinLobbyForAuthUser(
        JoinGameLobbyRequest(
          joinCode: a.lobbyId,
          displayName: 'B',
          preferredTeam: otherTeam,
        ),
        authUserId: 'user-b',
      );
      expect(rejoined.seat, seatBefore);
    });
  });
}
