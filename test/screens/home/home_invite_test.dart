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

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<String> pumpInvitedHome(WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(412, 915) * 2
      ..devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final authority = TableAuthority(runtimeFactory: testRuntime);
    final lobby = await tester.runAsync(() async {
      final host = await authority.createLobby(
        const CreateGameLobbyRequest(
          displayName: 'Anna',
          visibility: GameLobbyVisibility.private,
        ),
      );
      return authority
          .watchLobby(host.lobbyId, accessToken: host.accessToken)
          .first;
    });
    final code = lobby!.joinCode!;
    await tester.pumpWidget(
      MaterialApp(
        home: HomeScreen(
          multiplayerBackend: LocalMultiplayerBackend(tableService: authority),
          accountService: LocalAccountService(),
          pageUrl: Uri.parse('https://example.org/tichu/?join=$code'),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    return code;
  }

  testWidgets('an invite link offers its game and joins it', (tester) async {
    final code = await pumpInvitedHome(tester);
    expect(find.text("You're invited to a game"), findsOneWidget);
    expect(find.text('Game code $code'), findsOneWidget);

    await tester.tap(find.text('Join game'));
    await tester.pumpAndSettle();
    expect(find.byType(LobbyScreen), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text("You're invited to a game"), findsNothing);

    // Dispose to stop the screen's refresh timer.
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an invite can be dismissed', (tester) async {
    await pumpInvitedHome(tester);
    await tester.tap(find.byTooltip('Dismiss invite'));
    await tester.pump();
    expect(find.text("You're invited to a game"), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });
}
