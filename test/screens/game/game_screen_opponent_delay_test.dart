import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/agents/bot_schupf.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/profile/auto_pass.dart';
import 'package:tichu/profile/game_options.dart';
import 'package:tichu/screens/game/game_screen.dart';
import 'package:tichu/screens/game/widgets/options_dialog.dart';
import 'package:tichu/services/local/app_bots.dart';
import 'package:tichu/services/sound_effects.dart';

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

  testWidgets('every option changed in a game takes effect and is saved', (
    tester,
  ) async {
    addTearDown(() {
      AppBots.schupf = BotSchupf.learned;
      SoundEffects.enabled = true;
    });
    final backend = FakeGameMatchService();
    final store = InMemoryGameOptionsStore();
    await tester.pumpWidget(
      MaterialApp(
        home: GameScreen(
          matchService: backend,
          sessionHandle: backend.sessionHandle,
          options: const GameOptions(
            autoPassMode: AutoPassMode.off,
            aiSuggestionEnabled: false,
          ),
          optionsStore: store,
        ),
      ),
    );
    // An Ace: nothing of ours beats it.
    backend.emit(
      buildPlayerSnapshot(
        currentPlayerId: testHumanId,
        hand: [
          Card(CardFace.three, CardColor.green),
          Card(CardFace.king, CardColor.green),
        ],
        deck: DeckState(
          getTurn([Card(CardFace.ace, CardColor.red)]),
          CardFace.none,
        ),
        lastPlayedBy: testOpponentRightId,
      ),
    );
    await tester.pump();
    await tester.tap(find.byIcon(Icons.settings));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    final dialog = tester.widget<OptionsDialog>(find.byType(OptionsDialog));

    dialog.onBotSchupfChanged(BotSchupf.twoHighCardsOdd);
    expect(AppBots.schupf, BotSchupf.twoHighCardsOdd);
    dialog.onSoundChanged(false);
    expect(SoundEffects.enabled, isFalse);

    // The turn that is already ours is passed.
    expect(backend.actions.whereType<PassAction>(), isEmpty);
    dialog.onAutoPassChanged(AutoPassMode.on);
    await tester.pump(const Duration(milliseconds: 1));
    expect(backend.actions.whereType<PassAction>(), hasLength(1));
    dialog.onAiSuggestionChanged(true);

    expect(
      await store.load(),
      const GameOptions(
        soundEnabled: false,
        botSchupf: BotSchupf.twoHighCardsOdd,
      ),
    );
    await tester.pump(const Duration(seconds: 1));
  });
}
