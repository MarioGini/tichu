import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tichu/screens/home/home_screen.dart';
import 'package:tichu/services/account/account_service.dart';

Future<void> _pumpHome(
  WidgetTester tester, {
  Size size = const Size(412, 839),
}) async {
  tester.view
    ..physicalSize = size * 2
    ..devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(home: HomeScreen(accountService: LocalAccountService())),
  );
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('first launch asks for the name, then shows it in the header', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pumpHome(tester);
    expect(find.text('Welcome!'), findsOneWidget);
    // Before the name is chosen the profile button is a plain icon.
    expect(find.byIcon(Icons.account_circle_outlined), findsOneWidget);

    await tester.enterText(find.byType(TextField), '');
    await tester.pump();
    expect(find.text('Enter a name to play'), findsOneWidget);
    final quick = find.widgetWithText(FilledButton, 'Quick match');
    expect(tester.widget<FilledButton>(quick).onPressed, isNull);

    await tester.enterText(find.byType(TextField), 'Mario');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));

    expect(find.text('Welcome!'), findsNothing);
    // One profile button: the player's initial replaces the icon.
    expect(find.byTooltip('Profile & stats'), findsOneWidget);
    expect(find.byIcon(Icons.account_circle_outlined), findsNothing);
    // On a phone the header shows the initial, labelled with the name.
    expect(find.bySemanticsLabel(RegExp('Mario')), findsWidgets);
    final saved = await tester.runAsync(() => LocalAccountService().load());
    expect(saved!.displayName, 'Mario');

    // Dispose to stop the screen's refresh timer.
    await tester.pumpWidget(const SizedBox());
    semantics.dispose();
  });

  testWidgets('a returning player renames on the profile', (tester) async {
    final account = await tester.runAsync(
      () => LocalAccountService().updateDisplayName('Mario'),
    );
    // Wide enough for the whole name in the header.
    await _pumpHome(tester, size: const Size(800, 1000));
    expect(find.text('Welcome!'), findsNothing);
    expect(find.text('Mario'), findsOneWidget);

    expect(find.byTooltip('Profile & stats'), findsOneWidget);
    await tester.tap(find.text('Mario'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Change name'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Mario G');
    await tester.tap(find.text('Save'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    // The profile shows the new name, and so does home after going back.
    expect(find.text('Mario G'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(find.text('Mario G'), findsOneWidget);
    final reloaded = await tester.runAsync(() => LocalAccountService().load());
    expect(reloaded!.displayName, 'Mario G');
    expect(reloaded.id, account!.id);

    await tester.pumpWidget(const SizedBox());
  });
}
