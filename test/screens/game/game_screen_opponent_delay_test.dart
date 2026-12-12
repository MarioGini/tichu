import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/profile/game_options.dart';
import 'package:tichu/screens/game/game_screen.dart';
import 'package:tichu/screens/game/widgets/options_dialog.dart';

import '../../utils/test_game_fixtures.dart';
import '../../utils/test_game_match_service.dart';

void main() {
  testWidgets('options dialog updates automated action delay and saves it', (
    tester,
  ) async {
    final backend = FakeGameMatchService();
    final store = InMemoryGameOptionsStore();

    await tester.pumpWidget(
      MaterialApp(
        home: GameScreen(
          matchService: backend,
          sessionHandle: backend.sessionHandle,
          optionsStore: store,
        ),
      ),
    );
    backend.emit(buildPlayerSnapshot(currentPlayerId: testHumanId));
    await tester.pump();

    await tester.tap(find.byIcon(Icons.settings));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.byType(OptionsDialog), findsOneWidget);

    final slider = tester.widget<Slider>(find.byType(Slider));
    slider.onChanged?.call(4);
    await tester.pump();

    expect(backend.automatedActionDelay, const Duration(seconds: 4));
    expect(await store.load(), const GameOptions(opponentDelaySeconds: 4));
  });

  testWidgets('the bots start with the saved delay', (tester) async {
    final backend = FakeGameMatchService();
    await tester.pumpWidget(
      MaterialApp(
        home: GameScreen(
          matchService: backend,
          sessionHandle: backend.sessionHandle,
          options: const GameOptions(opponentDelaySeconds: 3),
          optionsStore: InMemoryGameOptionsStore(),
        ),
      ),
    );
    await tester.pump();

    expect(backend.automatedActionDelay, const Duration(seconds: 3));
  });
}
