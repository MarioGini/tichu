// Renders the seat tiles (card count, finish position, Tichu badge) in
// their states and writes a PNG, so the badges can be checked visually:
//
//   flutter test tool/ui_preview/seat_tiles_preview_test.dart --update-goldens
//
// Output: tool/ui_preview/out/seat_tiles.png (git-ignored).
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/theme/app_theme.dart';
import 'package:tichu/widgets/opponent_display.dart';

import 'phone_screens_test.dart' show loadFonts;

OpponentDisplay _seat({
  required String name,
  bool isBot = true,
  int cardCount = 9,
  bool isActive = false,
  int? finishPosition,
  bool tichu = false,
  bool grand = false,
  bool isOurTeam = false,
  bool pill = false,
}) => OpponentDisplay(
  name: name,
  cardCount: finishPosition != null ? 0 : cardCount,
  isActive: isActive,
  isFinished: finishPosition != null,
  tichuDeclared: tichu || grand,
  grandTichuDeclared: grand,
  finishPosition: finishPosition,
  isBot: isBot,
  isOurTeam: isOurTeam,
  teamScore: 35,
  pill: pill,
);

void main() {
  setUpAll(loadFonts);

  testWidgets('seat tiles', (tester) async {
    tester.view
      ..physicalSize = const Size(760, 420) * 2
      ..devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    List<OpponentDisplay> row({required bool pill}) => [
      _seat(name: 'Alice', pill: pill),
      _seat(name: 'Bob', isActive: true, cardCount: 14, pill: pill),
      _seat(
        name: 'Mario',
        isBot: false,
        isOurTeam: true,
        tichu: true,
        cardCount: 3,
        pill: pill,
      ),
      _seat(name: 'Carol', finishPosition: 1, pill: pill),
      _seat(name: 'Bob', finishPosition: 2, grand: true, pill: pill),
      _seat(
        name: 'Mario',
        isBot: false,
        isOurTeam: true,
        finishPosition: 3,
        pill: pill,
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.darkTheme,
        home: Scaffold(
          backgroundColor: const Color(0xFF0E5A3E),
          body: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                Row(
                  children: [
                    for (final seat in row(pill: false))
                      SizedBox.square(dimension: 120, child: seat),
                  ],
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final seat in row(pill: true))
                      SizedBox(width: 170, height: 48, child: seat),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('out/seat_tiles.png'),
    );
  });
}
