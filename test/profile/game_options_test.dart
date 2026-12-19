import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tichu/agents/bot_schupf.dart';
import 'package:tichu/game/auto_pass.dart';
import 'package:tichu/profile/game_options.dart';

void main() {
  const changed = GameOptions(
    opponentDelaySeconds: 2.5,
    autoPassMode: AutoPassMode.limited,
    soundEnabled: false,
    aiSuggestionEnabled: false,
    botSchupf: BotSchupf.twoHighCardsOdd,
  );

  test('round-trips through JSON', () {
    expect(GameOptions.fromJson(changed.toJson()), changed);
  });

  test('missing or unknown values fall back to the defaults', () {
    expect(
      GameOptions.fromJson(const {
        'autoPassMode': 'sometimes',
        'soundEnabled': false,
        'botSchupf': 'model',
      }),
      const GameOptions(soundEnabled: false),
    );
  });

  group('SharedPreferencesGameOptionsStore', () {
    const store = SharedPreferencesGameOptionsStore();

    test('loads the defaults when nothing is saved', () async {
      SharedPreferences.setMockInitialValues({});
      expect(await store.load(), const GameOptions());
    });

    test('loads what it saved', () async {
      SharedPreferences.setMockInitialValues({});
      await store.save(changed);
      expect(await store.load(), changed);
    });

    test('loads the defaults from corrupt data', () async {
      SharedPreferences.setMockInitialValues({
        SharedPreferencesGameOptionsStore.storageKey: '{not json',
      });
      expect(await store.load(), const GameOptions());
    });
  });
}
