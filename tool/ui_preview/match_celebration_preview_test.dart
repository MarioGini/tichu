// Renders the match (double win) celebration over the game screen frame by
// frame and writes PNGs, to assemble a GIF of the animation:
//
//   flutter test tool/ui_preview/match_celebration_preview_test.dart
//   ffmpeg -framerate 25 -i tool/ui_preview/out/match/%03d.png ... match.gif
//
// Output: tool/ui_preview/out/match/NNN.png (git-ignored).
// Not part of the normal test run (lives under tool/).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/screens/game/game_screen.dart';
import 'package:tichu/screens/game/widgets/tichu_celebration_overlay.dart';
import 'package:tichu/theme/app_theme.dart';

import '../../test/utils/test_game_fixtures.dart';
import '../../test/utils/test_game_match_service.dart';
import 'phone_screens_test.dart' show fullHand, loadFonts;

void main() {
  setUpAll(loadFonts);

  testWidgets('match celebration frames', (tester) async {
    const size = Size(412, 915);
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final backend = FakeGameMatchService();
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: ThemeMode.dark,
        home: GameScreen(
          matchService: backend,
          sessionHandle: backend.sessionHandle,
        ),
      ),
    );
    backend.emit(
      buildPlayerSnapshot(
        currentPlayerId: testHumanId,
        hand: fullHand.sublist(0, 6),
      ),
    );
    await tester.pump();
    await tester.runAsync(() async {
      for (final element in find.byType(Image).evaluate()) {
        final widget = element.widget as Image;
        await precacheImage(widget.image, element);
      }
    });
    await tester.pump(const Duration(milliseconds: 300));

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(
      PageRouteBuilder<void>(
        opaque: false,
        transitionDuration: Duration.zero,
        pageBuilder: (context, animation, secondaryAnimation) =>
            const TichuCelebrationOverlay(
              message: 'Bot 2 and You went out first and second!',
              label: 'MATCH',
              icon: Icons.celebration,
              showPenguinFirework: true,
            ),
      ),
    );

    final out = Directory('tool/ui_preview/out/match')
      ..createSync(recursive: true);
    const frameMs = 40;
    const frames = 3600 ~/ frameMs;
    for (var i = 0; i < frames; i++) {
      await tester.pump(
        i == 0 ? Duration.zero : const Duration(milliseconds: frameMs),
      );
      await tester.runAsync(() async {
        final image = await captureImage(
          find.byType(MaterialApp).evaluate().single,
        );
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        File('${out.path}/${i.toString().padLeft(3, '0')}.png')
            .writeAsBytesSync(bytes!.buffer.asUint8List());
      });
    }
  });
}
