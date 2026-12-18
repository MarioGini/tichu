import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tichu/screens/home/home_screen.dart';
import 'package:tichu/screens/rules/rules_screen.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final size in const [Size(360, 780), Size(844, 390), Size(1280, 800)]) {
    testWidgets('the rules fit at ${size.width.toInt()}x'
        '${size.height.toInt()}', (tester) async {
      tester.view
        ..physicalSize = size * 2
        ..devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const MaterialApp(home: RulesScreen()));

      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(find.text('Scoring'), 300);
      expect(find.text('Scoring'), findsOneWidget);
    });
  }

  testWidgets('home opens the rules from the header', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
    await tester.pump();

    await tester.tap(find.byTooltip('How to play'));
    await tester.pumpAndSettle();
    expect(find.byType(RulesScreen), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    // Dispose to stop the home screen's refresh timer.
    await tester.pumpWidget(const SizedBox());
  });
}
