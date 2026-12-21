import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/screens/home/home_screen.dart';
import 'package:tichu/services/account/account_service.dart';
import 'package:tichu/services/local/table_authority.dart';
import 'package:tichu/services/multiplayer/multiplayer_backend.dart';

import '../../utils/test_bots.dart';

class _CountingAuthority extends TableAuthority {
  _CountingAuthority() : super(runtimeFactory: testRuntime);

  int listCalls = 0;

  @override
  Future<List<GameLobbyListEntry>> listGames() {
    listCalls++;
    return super.listGames();
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('open games are not polled while another screen is on top', (
    tester,
  ) async {
    final authority = _CountingAuthority();
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: HomeScreen(
          multiplayerBackend: LocalMultiplayerBackend(tableService: authority),
          accountService: LocalAccountService(),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 7));
    expect(authority.listCalls, greaterThan(1));

    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const SizedBox()),
    );
    await tester.pumpAndSettle();
    final covered = authority.listCalls;
    await tester.pump(const Duration(seconds: 10));
    expect(authority.listCalls, covered);

    // Dispose to stop the screen's refresh timer.
    await tester.pumpWidget(const SizedBox());
  });
}
