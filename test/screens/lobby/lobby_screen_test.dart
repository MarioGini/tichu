import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/screens/lobby/lobby_screen.dart';
import 'package:tichu/services/local/table_authority.dart';
import 'package:tichu/services/multiplayer/multiplayer_backend.dart';

void main() {
  testWidgets('back leaves the lobby and frees the seat', (tester) async {
    final tableService = TableAuthority();
    final backend = LocalMultiplayerBackend(tableService: tableService);
    final host = await tableService.createLobby(
      const CreateGameLobbyRequest(displayName: 'Host', gameName: 'Table'),
    );
    final guest = await tableService.joinLobby(
      JoinGameLobbyRequest(joinCode: host.lobbyId, displayName: 'Guest'),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => LobbyScreen(
                  multiplayerBackend: backend,
                  sessionHandle: guest,
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(LobbyScreen), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(find.byType(LobbyScreen), findsNothing);
    final games = await tableService.listGames();
    expect(games.single.occupiedSeats, 1);
  });

  testWidgets('back leaves the screen even when leaving fails', (tester) async {
    final tableService = TableAuthority();
    final backend = LocalMultiplayerBackend(tableService: tableService);
    final host = await tableService.createLobby(
      const CreateGameLobbyRequest(displayName: 'Host', gameName: 'Table'),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => LobbyScreen(
                  multiplayerBackend: backend,
                  sessionHandle: host,
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    // The lobby is gone (e.g. a server restart): leaving it fails.
    await tableService.leaveLobby(host.lobbyId, accessToken: host.accessToken);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(LobbyScreen), findsNothing);
  });
}
