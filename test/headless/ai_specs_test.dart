import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/agents/tichu_ai.dart';
import 'package:tichu/headless/ai_specs.dart';

const _testNet = 'test/fixtures/value_transformer_test_net.safetensors';

void main() {
  test('heuristic: no nets, no search', () {
    final ai = loadAi('heuristic');
    expect(ai.name, 'heuristic');
    expect(ai.search, isNull);
  });

  test('v10: the shipped bot and its endgame search', () {
    final ai = loadAi('v10');
    expect(ai.search, isA<EndgameSearcher>());
    expect((ai.search! as EndgameSearcher).value, isNull);
    expect(ai.agent('p1').playerId, 'p1');
    expect(
      (ai as BotAi).bot.endgameSearch.toString(),
      ShippedBots.endgameSearch.toString(),
    );
  });

  test('value-search: the whole round, value-net leaves', () {
    final ai = loadAi('value-search:value=$_testNet,leaf=3,budget=20');
    expect(
      (ai.search! as EndgameSearcher).value,
      isA<TransformerLeafEvaluator>(),
    );
    final search = (ai as BotAi).bot.endgameSearch!;
    expect(search.maxCards, 14);
    expect(search.leafAfter, 3);
    expect(search.halvingBudget, 20);
  });

  test('bad specs are refused', () {
    expect(() => loadAi('v99'), throwsFormatException);
    expect(() => loadAi('v10:leaf=3'), throwsFormatException);
    expect(() => loadAi('value-search'), throwsFormatException);
    expect(() => loadAi('value-search:$_testNet'), throwsFormatException);
  });
}
