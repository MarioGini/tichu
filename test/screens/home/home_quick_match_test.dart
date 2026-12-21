import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/screens/home/home_screen.dart';
import 'package:tichu/screens/lobby/lobby_screen.dart';
import 'package:tichu/services/account/account_service.dart';
import 'package:tichu/services/local/table_authority.dart';
import 'package:tichu/services/multiplayer/multiplayer_backend.dart';

import '../../utils/test_bots.dart';

Future<void> _pumpHome(WidgetTester tester, TableAuthority authority) async {
  tester.view
    ..physicalSize = const Size(412, 915) * 2
    ..devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: HomeScreen(
        multiplayerBackend: LocalMultiplayerBackend(tableService: authority),
        accountService: LocalAccountService(),
        // No game is played: the bots need not load.
        loadBots: () async {},
      ),
    ),
  );
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
}

/// The host of each open game of [authority] (expects exactly one game).
Future<List<String?>> _hostNames(TableAuthority authority) async {
  final games = await authority.listGames();
  expect(games, hasLength(1));
  return [for (final game in games) game.hostDisplayName];
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('quick match joins the open game closest to starting', (
    tester,
  ) async {
    final authority = TableAuthority(runtimeFactory: testRuntime);
    await tester.runAsync(() async {
      await authority.createLobby(
        const CreateGameLobbyRequest(displayName: 'Anna', gameName: 'Empty'),
      );
      final busy = await authority.createLobby(
        const CreateGameLobbyRequest(displayName: 'Luca', gameName: 'Busy'),
      );
      await authority.joinLobby(
        JoinGameLobbyRequest(joinCode: busy.lobbyId, displayName: 'Mia'),
      );
    });
    await _pumpHome(tester, authority);

    await tester.tap(find.text('Quick match'));
    await tester.pumpAndSettle();

    expect(find.byType(LobbyScreen), findsOneWidget);
    expect(find.text('Busy'), findsOneWidget, reason: 'the lobby title');
    final busy = (await authority.listGames()).firstWhere(
      (g) => g.gameName == 'Busy',
    );
    expect(busy.occupiedSeats, 3);

    // Dispose to stop the screen's refresh timer.
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('quick match opens a public game when none is open', (
    tester,
  ) async {
    final authority = TableAuthority(runtimeFactory: testRuntime);
    await _pumpHome(tester, authority);

    await tester.tap(find.text('Quick match'));
    await tester.pumpAndSettle();

    expect(find.byType(LobbyScreen), findsOneWidget);
    expect(await _hostNames(authority), ['Player']);
    final game = (await authority.listGames()).single;
    expect(game.visibility, GameLobbyVisibility.public);

    await tester.pumpWidget(const SizedBox());
  });
}
