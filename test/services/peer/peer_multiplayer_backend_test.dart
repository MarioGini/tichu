import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_match.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/services/local/local_match_runtime.dart';
import 'package:tichu/services/local/table_authority.dart';
import 'package:tichu/services/peer/joined_games_store.dart';
import 'package:tichu/services/peer/peer_multiplayer_backend.dart';
import 'package:tichu/services/peer/peer_network.dart';
import 'package:tichu/services/request_rejected_exception.dart';

import '../../utils/test_bots.dart';
import '../local/local_table_fixtures.dart';
import 'in_memory_peer_network.dart';

PeerMultiplayerBackend _device(
  PeerHub hub,
  String id, {
  JoinedGamesStore? joinedGames,
}) => PeerMultiplayerBackend(
  connect: () async => hub.connect(id),
  joinedGames: joinedGames,
  authority: TableAuthority(
    runtimeFactory: () => LocalMatchRuntime(
      agentFactory: testBots.build,
      engine: StaticMultiplayerEngine(),
    ),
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
      visibility: visibility,
    ),
  );

  Future<String> joinCodeOf(GameSessionHandle handle) async {
    final lobby = await host.sessionService
        .watchLobby(handle.lobbyId, accessToken: handle.accessToken)
        .first;
    return lobby.joinCode!;
  }

  Future<int> openSeatOf(GameSessionHandle handle) async {
    final lobby = await host.sessionService
        .watchLobby(handle.lobbyId, accessToken: handle.accessToken)
        .first;
    return lobby.seats
        .firstWhere((seat) => seat.state == GameLobbySeatState.open)
        .seat;
  }

  Future<void> addBot(GameSessionHandle handle, int seat) =>
      host.sessionService.claimSeat(
        handle.lobbyId,
        accessToken: handle.accessToken,
        seat: seat,
        type: PlayerType.automated,
        automatedDisplayName: 'Bot',
      );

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

    // The host adds two bots and starts.
    final guestLobby = guest.sessionService
        .watchLobby(guestHandle.lobbyId, accessToken: guestHandle.accessToken)
        .asBroadcastStream();
    final firstLobby = await guestLobby.first;
    expect(firstLobby.localPlayerId, guestHandle.playerId);
    expect(firstLobby.isLocalPlayerHost, isFalse);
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
    expect(
      ready.seats.where((s) => s.state == GameLobbySeatState.occupied),
      hasLength(4),
    );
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
      ),
      accessToken: guestHandle.accessToken,
    );
    final afterGuest = await _firstWhere(
      guestMatch,
      (view) => view.snapshot.hand.isEmpty,
    );
    expect(afterGuest.snapshot.lastPlayedBy, guestHandle.playerId);
  });

  test('a host with the app open in two tabs serves its guests', () async {
    // Both tabs are one account, so both read the same inbox.
    final otherTab = _device(hub, 'host-device');
    addTearDown(otherTab.dispose);
    await otherTab.sessionService.listGames();

    final handle = await createGame();
    final code = await joinCodeOf(handle);
    await _eventually(
      guest.sessionService.listGames,
      (games) => games.isNotEmpty,
    );
    final guestHandle = await guest.sessionService.joinLobby(
      JoinGameLobbyRequest(joinCode: code, displayName: 'Guest'),
    );
    final seat = await openSeatOf(handle);
    await guest.sessionService.claimSeat(
      guestHandle.lobbyId,
      accessToken: guestHandle.accessToken,
      seat: seat,
    );
    final lobby = await _firstWhere(
      guest.sessionService.watchLobby(
        guestHandle.lobbyId,
        accessToken: guestHandle.accessToken,
      ),
      (lobby) => lobby.seats[seat].displayName == 'Guest',
    );
    expect(lobby.lobbyId, handle.lobbyId);
    final refusals = [
      for (final m in hub.sent)
        if (m.to == 'guest-device' && m.message['error'] != null) m.message,
    ];
    expect(refusals, isEmpty, reason: 'the other tab stays out of it');
  });

  test('the directory is only told when a listing changes', () async {
    final handle = await createGame();
    final code = await joinCodeOf(handle);
    await _eventually(
      guest.sessionService.listGames,
      (games) => games.isNotEmpty,
    );
    final guestHandle = await guest.sessionService.joinLobby(
      JoinGameLobbyRequest(joinCode: code, displayName: 'Guest'),
    );
    // Joining takes a seat: the listing shows it.
    await _eventually(
      guest.sessionService.listGames,
      (games) => games.single.occupiedSeats == 2,
    );
    final calls = hub.hostCalls;

    // Changing seats keeps the seat count, so the listing stays the same.
    final openSeat = await openSeatOf(handle);
    for (final seat in [openSeat, guestHandle.seat!, openSeat]) {
      await guest.sessionService.claimSeat(
        guestHandle.lobbyId,
        accessToken: guestHandle.accessToken,
        seat: seat,
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(hub.hostCalls, calls);
  });

  test('a lost update reaches the guest before its next renewal', () async {
    final handle = await createGame();
    final code = await joinCodeOf(handle);
    await _eventually(
      guest.sessionService.listGames,
      (games) => games.isNotEmpty,
    );
    final guestHandle = await guest.sessionService.joinLobby(
      JoinGameLobbyRequest(joinCode: code, displayName: 'Guest'),
    );
    final guestLobby = guest.sessionService
        .watchLobby(guestHandle.lobbyId, accessToken: guestHandle.accessToken)
        .asBroadcastStream();
    await guestLobby.first;
    final seat = await openSeatOf(handle);

    // The first push to the guest is lost; the renewal is 10 s away.
    var lost = false;
    hub.lose = (from, to, message) {
      if (lost || to != 'guest-device' || message['kind'] != 'push') {
        return false;
      }
      return lost = true;
    };
    final started = DateTime.now();
    await addBot(handle, seat);
    await _firstWhere(
      guestLobby,
      (lobby) => lobby.seats[seat].displayName == 'Bot',
    );
    expect(lost, isTrue);
    expect(
      DateTime.now().difference(started),
      lessThan(const Duration(seconds: 5)),
    );
  });

  test('the network, not the sender, says who sent a message', () async {
    final handle = await createGame();
    final code = await joinCodeOf(handle);
    await _eventually(
      guest.sessionService.listGames,
      (games) => games.isNotEmpty,
    );

    // Joins in the guest's name, to seat the guest's account unasked.
    final intruder = hub.connect('intruder');
    await intruder.network.send('host-device', {
      'kind': 'request',
      'id': 'r1',
      'from': 'guest-device',
      'action': 'join-lobby',
      'body': {
        'request': {'joinCode': code, 'displayName': 'Guest'},
      },
    });
    await _eventually(
      () async => hub.sent.where((m) => m.message['id'] == 'r1').length,
      (answers) => answers >= 2,
    );
    final answer = hub.sent.lastWhere((m) => m.message['id'] == 'r1');
    expect(answer.to, 'intruder', reason: "the seat is the intruder's");
  });

  test('a full game is not listed', () async {
    final handle = await createGame();
    await _eventually(
      guest.sessionService.listGames,
      (games) => games.isNotEmpty,
    );
    for (var i = 0; i < 3; i++) {
      await addBot(handle, await openSeatOf(handle));
    }
    // Before the next refresh of the listings (every 15 s).
    await _eventually(guest.sessionService.listGames, (games) => games.isEmpty);
  });

  test('a game leaves the list as soon as its host leaves', () async {
    final handle = await createGame();
    await _eventually(
      guest.sessionService.listGames,
      (games) => games.isNotEmpty,
    );
    await host.sessionService.leaveLobby(
      handle.lobbyId,
      accessToken: handle.accessToken,
    );
    await _eventually(guest.sessionService.listGames, (games) => games.isEmpty);
  });

  test('a host leaving its lobby closes it for the guests', () async {
    final handle = await createGame();
    final code = await joinCodeOf(handle);
    await _eventually(
      guest.sessionService.listGames,
      (games) => games.isNotEmpty,
    );
    final guestHandle = await guest.sessionService.joinLobby(
      JoinGameLobbyRequest(joinCode: code, displayName: 'Guest'),
    );
    final guestLobby = guest.sessionService
        .watchLobby(guestHandle.lobbyId, accessToken: guestHandle.accessToken)
        .asBroadcastStream();
    await guestLobby.first;

    await host.sessionService.leaveLobby(
      handle.lobbyId,
      accessToken: handle.accessToken,
    );

    await expectLater(
      guestLobby.drain<void>().timeout(const Duration(seconds: 5)),
      throwsA(
        isA<RequestRejectedException>().having(
          (e) => e.message,
          'message',
          contains('closed'),
        ),
      ),
    );
    await _eventually(
      () async => hub.connect('x').directory.findHost(code),
      (host) => host == null,
    );
  });

  test('a guest finds its game again after the app restarts', () async {
    final joinedGames = InMemoryJoinedGamesStore();
    await guest.dispose();
    guest = _device(hub, 'guest-device', joinedGames: joinedGames);
    final handle = await createGame(visibility: GameLobbyVisibility.private);
    final code = await joinCodeOf(handle);
    await _eventually(
      () async => hub.connect('x').directory.findHost(code),
      (host) => host != null,
    );
    final guestHandle = await guest.sessionService.joinLobby(
      JoinGameLobbyRequest(joinCode: code, displayName: 'Guest'),
    );
    await guest.sessionService
        .watchLobby(guestHandle.lobbyId, accessToken: guestHandle.accessToken)
        .first;

    // A reload: only the stored games survive.
    await guest.dispose();
    guest = _device(hub, 'guest-device', joinedGames: joinedGames);
    final games = await _eventually(
      guest.sessionService.listGames,
      (games) => games.isNotEmpty,
    );
    expect(games.single.lobbyId, code);
    expect(games.single.gameName, 'Table');
    final again = await guest.sessionService.joinLobby(
      JoinGameLobbyRequest(joinCode: code, displayName: 'Guest'),
    );
    expect(again.playerId, guestHandle.playerId, reason: 'the same seat');

    // Once the game is over it is forgotten.
    await host.sessionService.leaveLobby(
      handle.lobbyId,
      accessToken: handle.accessToken,
    );
    await _eventually(guest.sessionService.listGames, (games) => games.isEmpty);
    expect(await joinedGames.load(), isEmpty);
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

    final seat = await openSeatOf(handle);

    // A third device that learned the token and lobby id.
    final intruder = hub.connect('intruder');
    final answers = intruder.network.inbox.asBroadcastStream();
    await intruder.network.send('host-device', {
      'kind': 'request',
      'id': 'r1',
      'from': 'intruder',
      'action': 'claim-seat',
      'body': {
        'lobbyId': guestHandle.lobbyId,
        'accessToken': guestHandle.accessToken,
        'seat': seat,
        'type': PlayerType.human.name,
      },
    });
    final answer = await answers.first.timeout(const Duration(seconds: 5));
    expect(answer['error'], 'rejected');
    final lobby = await host.sessionService
        .watchLobby(handle.lobbyId, accessToken: handle.accessToken)
        .first;
    expect(lobby.seats[seat].state, GameLobbySeatState.open);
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
      guest.sessionService.claimSeat(
        guestHandle.lobbyId,
        accessToken: guestHandle.accessToken,
        seat: 3,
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
          runtimeFactory: () => LocalMatchRuntime(
            agentFactory: testBots.build,
            engine: StaticMultiplayerEngine(),
          ),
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

    final seat = await openSeatOf(handle);

    // Back, then Rejoin at once: two lobby screens watch for a moment.
    final first = watchAsGuest().listen((_) {});
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final second = watchAsGuest();
    final updated = _firstWhere(
      second,
      (lobby) => lobby.seats[seat].displayName == 'Bot',
    );
    // The old screen closes only after the new one started watching.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await first.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 50));

    await addBot(handle, seat);
    await updated;
  });

  test('solo games stay on the device and need no network', () async {
    final offline = PeerMultiplayerBackend(
      connect: () => Future<PeerConnection>.error(Exception('offline')),
      authority: TableAuthority(
        runtimeFactory: () => LocalMatchRuntime(
          agentFactory: testBots.build,
          engine: StaticMultiplayerEngine(),
        ),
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
