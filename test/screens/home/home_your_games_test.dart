import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tichu/screens/home/home_screen.dart';
import 'package:tichu/screens/lobby/lobby_screen.dart';
import 'package:tichu/services/account/account_service.dart';
import 'package:tichu/services/local/table_authority.dart';
import 'package:tichu/services/multiplayer/multiplayer_backend.dart';

import '../../utils/test_bots.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('a game left with back stays on home to rejoin', (tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final authority = TableAuthority(runtimeFactory: testRuntime);
    await tester.pumpWidget(
      MaterialApp(
        home: HomeScreen(
          multiplayerBackend: LocalMultiplayerBackend(tableService: authority),
          accountService: LocalAccountService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Create a private game, then step out of its lobby with back.
    await tester.tap(find.text('Create game'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Private'));
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    expect(find.byType(LobbyScreen), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(find.byType(LobbyScreen), findsNothing);
    expect(find.text('Rejoin'), findsOneWidget);
    expect(authority.lobbyIds, hasLength(1), reason: 'the game is kept');

    // Rejoin, then leave for good.
    await tester.tap(find.text('Rejoin'));
    await tester.pumpAndSettle();
    expect(find.byType(LobbyScreen), findsOneWidget);
    await tester.tap(find.text('Leave'));
    await tester.pumpAndSettle();

    expect(find.text('Rejoin'), findsNothing);
    expect(authority.lobbyIds, isEmpty);

    // Dispose to stop the screen's refresh timer.
    await tester.pumpWidget(const SizedBox());
  });
}
