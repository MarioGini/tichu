import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tichu/app_version.dart';
import 'package:tichu/screens/home/home_screen.dart';
import 'package:tichu/screens/home/widgets/home_dialogs.dart';

void main() {
  for (final size in const [Size(390, 844), Size(844, 390)]) {
    final label = '${size.width.toInt()}x${size.height.toInt()}';

    testWidgets('profile is in the top right corner at $label', (tester) async {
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

    testWidgets('the build shows in the bottom right corner at $label', (
      tester,
    ) async {
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
      await tester.pump();

      // `dev` without TICHU_COMMIT.
      final build = tester.getRect(find.text('build $appVersion'));
      expect(build.bottom, greaterThan(size.height - 30));
      expect(build.right, greaterThan(size.width - 30));

      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('private games are joined from the games list', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
    await tester.pump();

    expect(find.text('Join with code'), findsNothing);
    await tester.tap(find.text('Enter code'));
    await tester.pumpAndSettle();
    expect(find.byType(JoinPrivateDialog), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
