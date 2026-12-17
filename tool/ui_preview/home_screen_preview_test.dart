// Renders the home screen at phone, landscape and desktop sizes and writes
// PNGs, so layout changes can be checked visually without a device:
//
//   flutter test tool/ui_preview/home_screen_preview_test.dart
//
// Output: tool/ui_preview/out/home_<scene>_<size>.png (git-ignored).
// Not part of the normal test run (lives under tool/).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/profile/game_history.dart';
import 'package:tichu/profile/game_history_store.dart';
import 'package:tichu/screens/home/home_screen.dart';
import 'package:tichu/services/account/account_service.dart';
import 'package:tichu/services/account/player_account.dart';
import 'package:tichu/services/local/table_authority.dart';
import 'package:tichu/services/multiplayer/multiplayer_backend.dart';
import 'package:tichu/theme/app_theme.dart';

import 'phone_screens_test.dart' show loadFonts;

/// Keeps the account in memory: previews need no device storage.
class _MemoryAccountService implements AccountService {
  _MemoryAccountService(String name)
    : _account = PlayerAccount(
        id: '3bbb0000-0000-4000-8000-000000000000',
        displayName: name,
        createdAt: DateTime(2026),
      );

  PlayerAccount _account;

  @override
  Future<PlayerAccount> load() async => _account;

  @override
  Future<PlayerAccount> updateDisplayName(String name) async =>
      _account = _account.copyWith(displayName: normalizeDisplayName(name));
}

const sizes = <Size>[Size(390, 844), Size(844, 390), Size(1280, 800)];

GameHistoryEntry _game(int i, {required bool won}) => GameHistoryEntry(
  gameId: 'g$i',
  startedAt: DateTime(2026, 12, i + 1),
  updatedAt: DateTime(2026, 12, i + 1),
  vsAi: true,
  partnerName: 'Bot',
  opponentNames: const ['Bot', 'Bot'],
  targetScore: 1000,
  ourScore: won ? 1020 : 760,
  theirScore: won ? 680 : 1010,
  complete: true,
  won: won,
  rounds: [
    for (var r = 0; r < 6; r++)
      RoundHistory(
        round: r + 1,
        ourPoints: 60,
        theirPoints: 40,
        myCall: r == 0
            ? TichuCall.tichu
            : (r == 3 && i.isEven ? TichuCall.tichu : TichuCall.none),
        wentOutFirst: r.isEven,
        ourDoubleWin: false,
        theirDoubleWin: false,
      ),
  ],
);

Future<void> _shoot(
  WidgetTester tester, {
  required String scene,
  required Size size,
  required bool returning,
}) async {
  tester.view
    ..physicalSize = size * 2
    ..devicePixelRatio = 2;
  addTearDown(tester.view.reset);

  final history = InMemoryGameHistoryStore();
  final authority = TableAuthority();
  if (returning) {
    await tester.runAsync(() async {
      for (var i = 0; i < 5; i++) {
        await history.save(_game(i, won: i != 2));
      }
      await authority.createLobby(
        const CreateGameLobbyRequest(
          displayName: 'Anna',
          gameName: 'Friday night',
        ),
      );
      await authority.createLobby(
        const CreateGameLobbyRequest(displayName: 'Luca', targetScore: 500),
      );
    });
  }

  final key = GlobalKey();
  await tester.pumpWidget(
    RepaintBoundary(
      key: key,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.darkTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: ThemeMode.dark,
        home: HomeScreen(
          multiplayerBackend: LocalMultiplayerBackend(tableService: authority),
          accountService: _MemoryAccountService(
            returning ? 'Mario' : PlayerAccount.defaultDisplayName,
          ),
          historyStore: history,
        ),
      ),
    ),
  );
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump(const Duration(milliseconds: 300));

  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final name = '${size.width.toInt()}x${size.height.toInt()}';
    File('tool/ui_preview/out/home_${scene}_$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(data!.buffer.asUint8List());
  });
  // Dispose to stop the screen's refresh timer.
  await tester.pumpWidget(const SizedBox.shrink());
}

void main() {
  setUpAll(loadFonts);
  for (final size in sizes) {
    testWidgets('first launch at $size', (tester) async {
      await _shoot(tester, scene: 'first', size: size, returning: false);
    });
    testWidgets('returning player at $size', (tester) async {
      await _shoot(tester, scene: 'returning', size: size, returning: true);
    });
  }
}
