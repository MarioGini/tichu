import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/screens/home/home_screen.dart';
import 'package:tichu/screens/home/widgets/home_dialogs.dart';
import 'package:tichu/screens/home/widgets/open_games_panel.dart';
import 'package:tichu/screens/lobby/lobby_screen.dart';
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

/// Keeps the handle of the game created last.
class _CreatingAuthority extends TableAuthority {
  _CreatingAuthority() : super(runtimeFactory: testRuntime);

  late GameSessionHandle created;

  @override
  Future<GameSessionHandle> createLobby(CreateGameLobbyRequest request) async =>
      created = await super.createLobby(request);
}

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

  group('layout', () {
    for (final size in const [Size(390, 844), Size(844, 390)]) {
      final label = '${size.width.toInt()}x${size.height.toInt()}';

      testWidgets('profile is in the top right corner at $label', (
        tester,
      ) async {
        tester.view
          ..physicalSize = size
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
        await tester.pump();

        final profile = tester.getRect(find.byTooltip('Profile & stats'));
        expect(profile.top, lessThan(60));
        expect(profile.right, greaterThan(size.width - 60));

        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    testWidgets('private games are joined with the code button', (
      tester,
    ) async {
      await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
      await tester.pump();

      await tester.tap(find.text('Join with code'));
      await tester.pumpAndSettle();
      expect(find.byType(JoinPrivateDialog), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  // Regression: opening the on-screen keyboard shrinks the body below the
  // short-screen breakpoint, which switched layouts and rebuilt the name
  // field, dropping focus and closing the keyboard again.
  testWidgets('name field keeps focus when the keyboard opens', (tester) async {
    tester.view
      ..physicalSize = const Size(412, 839) * 2
      ..devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
    // First launch: the welcome card asks for the name.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();

    await tester.tap(find.byType(TextField));
    await tester.pump();
    final editable = find.byType(EditableText);
    expect(tester.widget<EditableText>(editable).focusNode.hasFocus, isTrue);

    // Keyboard takes ~330 logical px.
    tester.view.viewInsets = const FakeViewPadding(bottom: 330 * 2);
    await tester.pump();

    expect(tester.widget<EditableText>(editable).focusNode.hasFocus, isTrue);
    await tester.enterText(find.byType(TextField), 'Mario');
    expect(find.text('Mario'), findsOneWidget);

    // Dispose to stop the screen's refresh timer.
    await tester.pumpWidget(const SizedBox());
  });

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

  testWidgets('a game left with back stays on home to rejoin', (tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final authority = _CreatingAuthority();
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
    final game = authority.created;
    final lobby = await authority
        .watchLobby(game.lobbyId, accessToken: game.accessToken)
        .first;
    final joinCode = lobby.joinCode!;
    expect(authority.hasJoinCode(joinCode), isTrue, reason: 'game is kept');

    // Rejoin, then leave for good.
    await tester.tap(find.text('Rejoin'));
    await tester.pumpAndSettle();
    expect(find.byType(LobbyScreen), findsOneWidget);
    await tester.tap(find.text('Leave'));
    await tester.pumpAndSettle();

    expect(find.text('Rejoin'), findsNothing);
    expect(authority.hasJoinCode(joinCode), isFalse);

    // Dispose to stop the screen's refresh timer.
    await tester.pumpWidget(const SizedBox());
  });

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

  testWidgets('refreshing rebuilds home only when the games changed', (
    tester,
  ) async {
    final authority = _CountingAuthority();
    await _pumpHome(tester, authority);
    OpenGamesPanel panel() => tester.widget(find.byType(OpenGamesPanel));

    Future<void> openGame(String host) =>
        authority.createLobby(CreateGameLobbyRequest(displayName: host));
    Future<void> refresh() async {
      final calls = authority.listCalls;
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(authority.listCalls, greaterThan(calls));
    }

    await openGame('Anna');
    await refresh();
    expect(find.textContaining('Anna'), findsWidgets);

    final before = panel();
    await refresh();
    expect(panel(), same(before));

    await openGame('Luca');
    await refresh();
    expect(find.textContaining('Luca'), findsWidgets);
    await tester.pumpWidget(const SizedBox());
  });
}
