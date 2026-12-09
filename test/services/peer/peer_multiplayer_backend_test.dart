import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_match.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/services/local/local_match_runtime.dart';
import 'package:tichu/services/local/table_authority.dart';
import 'package:tichu/services/peer/peer_multiplayer_backend.dart';
import 'package:tichu/services/peer/peer_network.dart';
import 'package:tichu/services/request_rejected_exception.dart';

import '../local/local_table_fixtures.dart';
import 'in_memory_peer_network.dart';

PeerMultiplayerBackend _device(PeerHub hub, String id) =>
    PeerMultiplayerBackend(
      connect: () async => hub.connect(id),
      authority: TableAuthority(
        runtimeFactory: () =>
            LocalMatchRuntime(engine: StaticMultiplayerEngine()),
      ),
      publishDelay: Duration.zero,
      requestTimeout: const Duration(seconds: 1),
    );

/// Polls [read] until [done] holds (timers run in real time here).
Future<T> _eventually<T>(
  Future<T> Function() read,
  bool Function(T value) done,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (true) {
    final value = await read();
    if (done(value)) return value;
    if (DateTime.now().isAfter(deadline)) {
      fail('Condition not met; last value: $value');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

/// Waits for the first value of [stream] matching [test].
Future<T> _firstWhere<T>(Stream<T> stream, bool Function(T value) test) =>
    stream.firstWhere(test).timeout(const Duration(seconds: 5));

void main() {
  late PeerHub hub;
  late PeerMultiplayerBackend host;
  late PeerMultiplayerBackend guest;

  setUp(() {
    hub = PeerHub();
    host = _device(hub, 'host-device');
    guest = _device(hub, 'guest-device');
  });

  tearDown(() async {
    await host.dispose();
    await guest.dispose();
    await hub.close();
  });

  Future<GameSessionHandle> createGame({
    GameLobbyVisibility visibility = GameLobbyVisibility.public,
  }) => host.sessionService.createLobby(
    CreateGameLobbyRequest(
      displayName: 'Host',
      gameName: 'Table',
      preferredTeam: 0,
      visibility: visibility,
    ),
  );

  Future<String> joinCodeOf(GameSessionHandle handle) async {
    final lobby = await host.sessionService
        .watchLobby(handle.lobbyId, accessToken: handle.accessToken)
        .first;
    return lobby.joinCode!;
  }

  test('a public game hosted on one device is listed on another', () async {
    final handle = await createGame();
    final code = await joinCodeOf(handle);

    final games = await _eventually(
      guest.sessionService.listGames,
      (games) => games.isNotEmpty,
    );
    expect(games.single.gameName, 'Table');
    expect(games.single.hostDisplayName, 'Host');
    expect(games.single.lobbyId, code, reason: 'joined with the code');
  });

  test('a private game is not listed but can be joined by code', () async {
    final handle = await createGame(visibility: GameLobbyVisibility.private);
    final code = await joinCodeOf(handle);
    await _eventually(
      () async => hub.connect('x').directory.findHost(code),
      (host) => host != null,
    );

    expect(await guest.sessionService.listGames(), isEmpty);
    final joined = await guest.sessionService.joinLobby(
      JoinGameLobbyRequest(joinCode: code, displayName: 'Guest'),
    );
    expect(joined.lobbyId, handle.lobbyId);

    final hostView = await _firstWhere(
      host.sessionService.watchLobby(
        handle.lobbyId,
        accessToken: handle.accessToken,
      ),
      (lobby) => lobby.seats.any((seat) => seat.displayName == 'Guest'),
    );
    expect(hostView.visibility, GameLobbyVisibility.private);
  });

  test('an unknown join code is refused', () async {
    await expectLater(
      guest.sessionService.joinLobby(
        const JoinGameLobbyRequest(joinCode: '12345', displayName: 'Guest'),
      ),
      throwsA(isA<RequestRejectedException>()),
    );
  });

  test(
    'a game left listed by an earlier run of the app is hidden and refused',
    () async {
      final handle = await createGame();
      final code = await joinCodeOf(handle);
      await _eventually(
        host.sessionService.listGames,
        (games) => games.isNotEmpty,
      );
      expect(
        (await host.sessionService.listGames()).single.lobbyId,
        code,
        reason: 'its own live game is listed for the host',
      );

      // A page reload: the game ends with the app, its entry stays listed.
      await host.dispose();
      host = _device(hub, 'host-device');

      expect(await host.sessionService.listGames(), isEmpty);
      await expectLater(
        host.sessionService.joinLobby(
          JoinGameLobbyRequest(joinCode: code, displayName: 'Host'),
        ),
        throwsA(
          isA<RequestRejectedException>().having(
            (e) => e.message,
            'message',
            contains('hosted by this account elsewhere'),
          ),
        ),
      );
    },
  );

  test('a guest plays a match hosted on another device', () async {
    final handle = await createGame();
    final code = await joinCodeOf(handle);
    await _eventually(
      guest.sessionService.listGames,
      (games) => games.isNotEmpty,
    );
    final guestHandle = await guest.sessionService.joinLobby(
      JoinGameLobbyRequest(joinCode: code, displayName: 'Guest'),
    );

    // The guest readies up remotely; the host adds two bots and starts.
    final guestLobby = guest.sessionService
        .watchLobby(guestHandle.lobbyId, accessToken: guestHandle.accessToken)
        .asBroadcastStream();
    final firstLobby = await guestLobby.first;
    expect(firstLobby.localPlayerId, guestHandle.playerId);
    expect(firstLobby.isLocalPlayerHost, isFalse);
    await guest.sessionService.setReadyState(
      guestHandle.lobbyId,
      accessToken: guestHandle.accessToken,
      isReady: true,
    );
    await host.sessionService.setReadyState(
      handle.lobbyId,
      accessToken: handle.accessToken,
      isReady: true,
    );
    for (final seat in [2, 3]) {
      await host.sessionService.claimSeat(
        handle.lobbyId,
        accessToken: handle.accessToken,
        seat: seat,
        type: PlayerType.automated,
        automatedDisplayName: 'Bot $seat',
      );
    }
    final ready = await _firstWhere(guestLobby, (lobby) => lobby.canStart);
    expect(ready.seats.where((s) => s.isReady), hasLength(4));
    await host.sessionService.startMatch(
      handle.lobbyId,
      accessToken: handle.accessToken,
    );
    final started = await _firstWhere(
      guestLobby,
      (lobby) => lobby.matchId != null,
    );
    final matchId = started.matchId!;

    // Each device sees its own hand only.
    final guestMatch = guest.matchService
        .watchMatch(matchId, accessToken: guestHandle.accessToken)
        .asBroadcastStream();
    final guestView = await guestMatch.first;
    final hostView = await host.matchService
        .watchMatch(matchId, accessToken: handle.accessToken)
        .first;
    expect(guestView.selfPlayerId, guestHandle.playerId);
    expect(guestView.snapshot.hand, hasLength(1));
    expect(guestView.snapshot.hand, isNot(hostView.snapshot.hand));
    // Every match view the guest's device received is the guest's own.
    final viewsToGuest = [
      for (final m in hub.sent)
        if (m.to == 'guest-device')
          for (final value in [
            m.message['value'], // pushed
            (m.message['result'] as Map?)?['value'], // answering a watch
          ])
            if (value is Map && value.containsKey('selfPlayerId')) value,
    ];
    expect(viewsToGuest, isNotEmpty);
    expect(viewsToGuest.map((view) => view['selfPlayerId']).toSet(), {
      guestHandle.playerId,
    });

    // The host moves; the guest's view is pushed. Then the guest moves.
    await host.matchService.submitAction(
      matchId,
      GameActionSubmission(
        clientActionId: 'host-1',
        action: PassAction(playerId: handle.playerId),
        expectedRevision: hostView.revision,
      ),
      accessToken: handle.accessToken,
    );
    final afterHost = await _firstWhere(
      guestMatch,
      (view) => view.snapshot.currentPlayerId == guestHandle.playerId,
    );
    await guest.matchService.submitAction(
      matchId,
      GameActionSubmission(
        clientActionId: 'guest-1',
        action: PlayTurnAction(
          playerId: guestHandle.playerId,
          cards: afterHost.snapshot.hand,
        ),
        expectedRevision: afterHost.revision,
      ),
      accessToken: guestHandle.accessToken,
    );
    final afterGuest = await _firstWhere(
      guestMatch,
      (view) => view.snapshot.hand.isEmpty,
    );
    expect(afterGuest.snapshot.lastPlayedBy, guestHandle.playerId);
  });

  test("another device cannot use a guest's access token", () async {
    final handle = await createGame();
    final code = await joinCodeOf(handle);
    await _eventually(
      guest.sessionService.listGames,
      (games) => games.isNotEmpty,
    );
    final guestHandle = await guest.sessionService.joinLobby(
      JoinGameLobbyRequest(joinCode: code, displayName: 'Guest'),
    );

    // A third device that learned the token and lobby id.
    final intruder = hub.connect('intruder');
    final answers = intruder.network.inbox.asBroadcastStream();
    await intruder.network.send('host-device', {
      'kind': 'request',
      'id': 'r1',
      'from': 'intruder',
      'action': 'set-ready-state',
      'body': {
        'lobbyId': guestHandle.lobbyId,
        'accessToken': guestHandle.accessToken,
        'isReady': true,
      },
    });
    final answer = await answers.first.timeout(const Duration(seconds: 5));
    expect(answer['error'], 'rejected');
    final lobby = await host.sessionService
        .watchLobby(handle.lobbyId, accessToken: handle.accessToken)
        .first;
    expect(
      lobby.seats.firstWhere((s) => s.playerId == guestHandle.playerId).isReady,
      isFalse,
    );
  });

  test('a guest whose host is gone is told so', () async {
    final handle = await createGame();
    final code = await joinCodeOf(handle);
    await _eventually(
      guest.sessionService.listGames,
      (games) => games.isNotEmpty,
    );
    final guestHandle = await guest.sessionService.joinLobby(
      JoinGameLobbyRequest(joinCode: code, displayName: 'Guest'),
    );

    hub.offline.add('host-device');
    await expectLater(
      guest.sessionService.setReadyState(
        guestHandle.lobbyId,
        accessToken: guestHandle.accessToken,
        isReady: true,
      ),
      throwsA(isA<HostUnreachableException>()),
    );
  });

  test(
    'a game created offline is published once the device is online',
    () async {
      var online = false;
      final flaky = PeerMultiplayerBackend(
        connect: () async {
          if (!online) throw Exception('offline');
          return hub.connect('flaky-device');
        },
        authority: TableAuthority(
          runtimeFactory: () =>
              LocalMatchRuntime(engine: StaticMultiplayerEngine()),
        ),
        publishDelay: Duration.zero,
        requestTimeout: const Duration(seconds: 1),
      );
      addTearDown(flaky.dispose);
      final handle = await flaky.sessionService.createLobby(
        const CreateGameLobbyRequest(
          displayName: 'Host',
          visibility: GameLobbyVisibility.private,
        ),
      );
      final code =
          (await flaky.sessionService
                  .watchLobby(handle.lobbyId, accessToken: handle.accessToken)
                  .first)
              .joinCode!;

      online = true;
      await flaky.sessionService.listGames();

      Future<GameSessionHandle?> tryJoin() async {
        try {
          return await guest.sessionService.joinLobby(
            JoinGameLobbyRequest(joinCode: code, displayName: 'G'),
          );
        } on RequestRejectedException {
          return null;
        }
      }

      final joined = await _eventually(tryJoin, (handle) => handle != null);
      expect(joined!.lobbyId, handle.lobbyId);
    },
  );

  test('the host joins its own game by code while offline', () async {
    final handle = await createGame();
    final code = await joinCodeOf(handle);
    hub.offline.add('host-device');

    final again = await host.sessionService.joinLobby(
      JoinGameLobbyRequest(joinCode: code, displayName: 'Host'),
    );
    expect(again.lobbyId, handle.lobbyId);
  });

  test('a guest who goes back and rejoins keeps getting updates', () async {
    final handle = await createGame();
    final code = await joinCodeOf(handle);
    await _eventually(
      guest.sessionService.listGames,
      (games) => games.isNotEmpty,
    );
    final guestHandle = await guest.sessionService.joinLobby(
      JoinGameLobbyRequest(joinCode: code, displayName: 'Guest'),
    );
    Stream<GameLobbySnapshot> watchAsGuest() => guest.sessionService.watchLobby(
      guestHandle.lobbyId,
      accessToken: guestHandle.accessToken,
    );

    // Back, then Rejoin at once: two lobby screens watch for a moment.
    final first = watchAsGuest().listen((_) {});
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final second = watchAsGuest();
    final updated = _firstWhere(
      second,
      (lobby) =>
          lobby.seats.any((seat) => seat.displayName == 'Host' && seat.isReady),
    );
    // The old screen closes only after the new one started watching.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await first.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 50));

    await host.sessionService.setReadyState(
      handle.lobbyId,
      accessToken: handle.accessToken,
      isReady: true,
    );
    await updated;
  });

  test('solo games stay on the device and need no network', () async {
    final offline = PeerMultiplayerBackend(
      connect: () => Future<PeerConnection>.error(Exception('offline')),
      authority: TableAuthority(
        runtimeFactory: () =>
            LocalMatchRuntime(engine: StaticMultiplayerEngine()),
      ),
    );
    addTearDown(offline.dispose);
    final handle = await offline.sessionService.createLobby(
      const CreateGameLobbyRequest(displayName: 'Solo'),
    );
    final lobby = await offline.sessionService
        .watchLobby(handle.lobbyId, accessToken: handle.accessToken)
        .first;
    expect(lobby.isLocalPlayerHost, isTrue);
    expect(hub.sent, isEmpty);
  });
}
