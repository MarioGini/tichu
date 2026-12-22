import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/app_bots.dart';
import 'package:tichu/agents/bot_schupf.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import '../utils/test_bots.dart';
import 'ai_test_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('loads once: every caller awaits the same load', () {
    // main starts the load and the home screen awaits it before a game.
    expect(identical(AppBots.load(), AppBots.load()), isTrue);
  });

  test('the belief net fits the way the bots pass', () async {
    await AppBots.load();
    addTearDown(() => AppBots.schupf = BotSchupf.learned);
    final learned = AppBots.belief;
    expect(learned, isNotNull);
    AppBots.schupf = BotSchupf.twoHighCardsOdd;
    final rule = AppBots.belief;
    expect(rule, isNotNull);
    expect(rule, isNot(same(learned)));
    AppBots.schupf = BotSchupf.bestToPartner;
    expect(AppBots.belief, same(rule));
  });

  test('loads the bundled play policy and makes legal moves', () async {
    await AppBots.load();
    // The shipped bots, in place of the tests' (flutter_test_config.dart).
    expect(AppBots.current, isNot(same(testBots)));
    expect(AppBots.current.schupfNet, isNotNull);
    expect(AppBots.current.tichuActor, isNotNull);
    expect(AppBots.current.grandActor, isNotNull);
    expect(AppBots.bots.schupfNet, isNotNull, reason: 'the default schupf');

    final hand = [
      Card(CardFace.two, CardColor.red),
      Card(CardFace.five, CardColor.blue),
      Card(CardFace.king, CardColor.green),
    ];
    final agent = AppBots.current.build(aiTestSelfId);
    final action = await agent.selectTurn(aiSnapshot(myHand: hand));
    expect(action, isA<PlayTurnAction>());
    final played = (action as PlayTurnAction).cards.single;
    expect(hand.any((c) => c.face == played.face), isTrue);
  });
}
