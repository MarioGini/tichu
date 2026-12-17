import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/profile/game_history.dart';
import 'package:tichu/profile/game_history_store.dart';
import 'package:tichu/screens/home/home_screen.dart';
import 'package:tichu/services/account/account_service.dart';

Future<void> _pumpHome(
  WidgetTester tester, {
  GameHistoryStore? historyStore,
}) async {
  tester.view
    ..physicalSize = const Size(412, 839) * 2
    ..devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: HomeScreen(
        accountService: LocalAccountService(),
        historyStore: historyStore ?? InMemoryGameHistoryStore(),
      ),
    ),
  );
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('first launch asks for the name, then shows it in the header', (
    tester,
  ) async {
    await _pumpHome(tester);
    expect(find.text('Welcome!'), findsOneWidget);
    expect(find.byTooltip('Change name'), findsNothing);

    await tester.enterText(find.byType(TextField), '');
    await tester.pump();
    expect(find.text('Enter a name to play'), findsOneWidget);
    final play = find.widgetWithText(FilledButton, 'Play vs AI');
    expect(tester.widget<FilledButton>(play).onPressed, isNull);

    await tester.enterText(find.byType(TextField), 'Mario');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));

    expect(find.text('Welcome!'), findsNothing);
    expect(find.byTooltip('Change name'), findsOneWidget);
    expect(find.text('Mario'), findsOneWidget);
    final saved = await tester.runAsync(() => LocalAccountService().load());
    expect(saved!.displayName, 'Mario');

    // Dispose to stop the screen's refresh timer.
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a returning player renames from the header', (tester) async {
    final account = await tester.runAsync(
      () => LocalAccountService().updateDisplayName('Mario'),
    );
    await _pumpHome(tester);
    expect(find.text('Welcome!'), findsNothing);
    expect(find.text('Mario'), findsOneWidget);

    await tester.tap(find.byTooltip('Change name'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Mario G');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));

    expect(find.text('Mario G'), findsOneWidget);
    final reloaded = await tester.runAsync(() => LocalAccountService().load());
    expect(reloaded!.displayName, 'Mario G');
    expect(reloaded.id, account!.id);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('played games show a stats strip', (tester) async {
    final history = InMemoryGameHistoryStore();
    await _pumpHome(tester, historyStore: history);
    expect(find.text('Win rate'), findsNothing);
    await tester.pumpWidget(const SizedBox());

    await tester.runAsync(
      () => history.save(
        GameHistoryEntry(
          gameId: 'g1',
          startedAt: DateTime(2026),
          updatedAt: DateTime(2026),
          vsAi: true,
          partnerName: 'Bot',
          opponentNames: const ['Bot', 'Bot'],
          targetScore: 1000,
          ourScore: 1000,
          theirScore: 600,
          complete: true,
          won: true,
          rounds: const [
            RoundHistory(
              round: 1,
              ourPoints: 300,
              theirPoints: 0,
              myCall: TichuCall.tichu,
              wentOutFirst: true,
              ourDoubleWin: false,
              theirDoubleWin: false,
            ),
          ],
        ),
      ),
    );
    await _pumpHome(tester, historyStore: history);
    expect(find.text('Win rate'), findsOneWidget);
    expect(find.text('100 %'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });
}
