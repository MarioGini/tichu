import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/screens/lobby/lobby_screen.dart';
import 'package:tichu/services/local/table_authority.dart';
import 'package:tichu/services/multiplayer/multiplayer_backend.dart';

import '../../utils/test_bots.dart';

/// Opens the lobby of [handle] from a button and records what it pops with.
Future<List<GameLobbySnapshot?>> _openLobby(
  WidgetTester tester,
  MultiplayerBackend backend,
  GameSessionHandle handle, {
  bool staysOpen = true,
  Uri? pageUrl,
}) async {
  final results = <GameLobbySnapshot?>[];
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async => results.add(
              await Navigator.of(context).push(
                MaterialPageRoute<GameLobbySnapshot>(
                  builder: (_) => LobbyScreen(
                    multiplayerBackend: backend,
                    sessionHandle: handle,
                    pageUrl: pageUrl,
                  ),
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  if (staysOpen) expect(find.byType(LobbyScreen), findsOneWidget);
  return results;
}

void main() {
  late TableAuthority tableService;
  late LocalMultiplayerBackend backend;
  late GameSessionHandle host;
  late GameSessionHandle guest;

  setUp(() async {
    tableService = TableAuthority(runtimeFactory: testRuntime);
    backend = LocalMultiplayerBackend(tableService: tableService);
    host = await tableService.createLobby(
      const CreateGameLobbyRequest(displayName: 'Host', gameName: 'Table'),
    );
    guest = await tableService.joinLobby(
      JoinGameLobbyRequest(joinCode: host.lobbyId, displayName: 'Guest'),
    );
  });

  testWidgets('back keeps the seat and returns the lobby', (tester) async {
    final results = await _openLobby(tester, backend, guest);

    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(find.byType(LobbyScreen), findsNothing);
    expect(results.single?.lobbyId, host.lobbyId);
    final games = await tableService.listGames();
    expect(games.single.occupiedSeats, 2);
  });

  testWidgets('leave frees the seat', (tester) async {
    final results = await _openLobby(tester, backend, guest);

    await tester.tap(find.text('Leave'));
    await tester.pumpAndSettle();

    expect(find.byType(LobbyScreen), findsNothing);
    expect(results.single, isNull);
    final games = await tableService.listGames();
    expect(games.single.occupiedSeats, 1);
  });

  testWidgets('leave leaves the screen even when leaving fails', (
    tester,
  ) async {
    await _openLobby(tester, backend, guest);
    // The seat is gone (e.g. a server restart): leaving it fails.
    await tableService.leaveLobby(host.lobbyId, accessToken: guest.accessToken);

    await tester.tap(find.text('Leave'));
    await tester.pumpAndSettle();
    expect(find.byType(LobbyScreen), findsNothing);
  });

  testWidgets('a lobby that is gone takes the player back', (tester) async {
    await tableService.leaveLobby(host.lobbyId, accessToken: guest.accessToken);
    await tableService.leaveLobby(host.lobbyId, accessToken: host.accessToken);

    final results = await _openLobby(tester, backend, guest, staysOpen: false);

    expect(find.byType(LobbyScreen), findsNothing);
    expect(results, [null], reason: 'home drops the game');
    expect(find.textContaining('Unknown lobbyId'), findsOneWidget);
  });

  testWidgets('invite copies the link to the game', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await _openLobby(
      tester,
      backend,
      guest,
      pageUrl: Uri.parse('https://example.org/tichu/'),
    );
    final code =
        (await tableService
                .watchLobby(host.lobbyId, accessToken: host.accessToken)
                .first)
            .joinCode!;

    await tester.tap(find.text('Invite'));
    await tester.pump();
    expect(copied.single, contains('https://example.org/tichu/?join=$code'));
    expect(
      find.text('Invite link copied: send it to your friends.'),
      findsOneWidget,
    );
  });
}
