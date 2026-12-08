import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tichu/screens/game/widgets/tichu_celebration_overlay.dart';

Widget _host(Widget overlay) => MaterialApp(
  theme: ThemeData(useMaterial3: true),
  home: Builder(
    builder: (context) => Scaffold(
      body: Center(
        child: TextButton(
          onPressed: () => Navigator.of(context).push(
            PageRouteBuilder<void>(
              opaque: false,
              pageBuilder: (_, _, _) => overlay,
            ),
          ),
          child: const Text('open'),
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets('own team success shows a trophy celebration', (tester) async {
    await tester.pumpWidget(
      _host(const TichuCelebrationOverlay(message: 'Ann made Tichu!')),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.byIcon(Icons.emoji_events), findsOneWidget);
    expect(find.byIcon(Icons.warning_amber), findsNothing);
    expect(find.text('Ann made Tichu!'), findsOneWidget);
    await tester.tap(find.text('Next'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(find.byType(TichuCelebrationOverlay), findsNothing);
  });

  testWidgets('opponent success is a plain notification', (tester) async {
    await tester.pumpWidget(
      _host(
        const TichuCelebrationOverlay(
          message: 'Bob made Tichu against your team.',
          isPositive: false,
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.info_outline), findsOneWidget);
    expect(find.byIcon(Icons.emoji_events), findsNothing);
    expect(find.byIcon(Icons.warning_amber), findsNothing);
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.byType(TichuCelebrationOverlay), findsNothing);
  });
}
