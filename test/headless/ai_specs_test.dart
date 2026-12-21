import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/agents/nn/nn_tichu_call_strategy.dart';
import 'package:tichu/agents/nn/play_transformer.dart';
import 'package:tichu/agents/nn/schupf_net.dart';
import 'package:tichu/agents/nn/tichu_call_actor.dart';
import 'package:tichu/agents/partner_convention.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/agents/smart_ai_agent.dart';
import 'package:tichu/agents/tichu_ai.dart';
import 'package:tichu/agents/tichu_call_strategy.dart';
import 'package:tichu/headless/ai_specs.dart';

import '../agents/mlp_safetensors_fixture.dart';

const _testNet = 'test/fixtures/value_transformer_test_net.safetensors';
const _testPlayNet = 'test/fixtures/play_transformer_test_net.safetensors';

void main() {
  test('heuristic: no nets, no search', () {
    final ai = loadAi('heuristic') as BotAi;
    expect(ai.name, 'heuristic');
    expect(ai.search, isNull);
  });

  test('v10: the shipped bot and its endgame search', () {
    final ai = loadAi('v10') as BotAi;
    expect(ai.search!.value, isNull);
    expect(ai.player('p1').playerId, 'p1');
    expect(
      ai.bot.endgameSearch.toString(),
      ShippedBots.endgameSearch.toString(),
    );
  });

  test('v11: the shipped value net and value search', () {
    final ai = loadAi('v11') as BotAi;
    expect(ai.search!.value, isA<TransformerLeafEvaluator>());
    expect(ai.bot.endgameSearch.toString(), ShippedBots.valueSearch.toString());
    final search = ai.bot.endgameSearch!;
    expect(search.maxCards, 14);
    expect(search.leafAfter, 8);
    expect(search.halvingBudget, 56);
    expect(() => loadAi('v11:leaf=3'), throwsFormatException);
  });

  test("v12 is the app's bot: ShippedBots.config, no options needed", () {
    TichuCallActor actor(String asset) =>
        TichuCallActor.fromBytes(File(asset).readAsBytesSync());
    final app = ShippedBots.config(
      play: LoadedNet.fromBytes(
        File(ShippedBots.playPolicyAsset).readAsBytesSync(),
      ),
      schupfNet: SchupfNet(
        LoadedNet.fromBytes(File(ShippedBots.schupfNetAsset).readAsBytesSync())
            .network,
      ),
      tichuActor: actor(ShippedBots.tichuActorAsset),
      grandActor: actor(ShippedBots.grandActorAsset),
    );
    final ai = loadAi('v12') as BotAi;
    final bot = ai.bot;
    expect(ai.search!.value, isA<TransformerLeafEvaluator>());
    expect(bot.endgameSearch.toString(), app.endgameSearch.toString());
    expect(bot.convention, app.convention);
    expect(bot.schupfNet, isNotNull);
    final x = List<double>.filled(callFeatureCount, 1);
    for (final (mine, theirs) in [
      (bot.tichuActor!, app.tichuActor!),
      (bot.grandActor!, app.grandActor!),
    ]) {
      expect(mine.marginWeight, theirs.marginWeight);
      expect(mine.residual.predict(x), theirs.residual.predict(x));
    }
    final state = List<double>.filled(bot.play!.network.inputSize, 1);
    expect(bot.play!.network.predict(state), app.play!.network.predict(state));
    final hand = List<double>.filled(SchupfNet.inputs, 1);
    expect(
      bot.schupfNet!.network.predictAll(hand),
      app.schupfNet!.network.predictAll(hand),
    );
    // Its parts can be swapped as v11's.
    final rule = (loadAi('v12:schupf=rule') as BotAi).bot;
    expect(rule.schupfNet, isNull);
    expect(rule.ruleSchupf, isTrue);
  });

  test('v11 is the former bot: ShippedBots.v11', () {
    final play = LoadedNet.fromBytes(
      File(ShippedBots.v11PlayPolicyAsset).readAsBytesSync(),
    );
    final app = ShippedBots.v11(play: play);
    final bot = (loadAi('v11') as BotAi).bot;
    expect(bot.ruleSchupf, app.ruleSchupf);
    expect(bot.ruleSchupf, isTrue);
    expect(bot.schupf, isNull);
    expect(bot.endgameSearch.toString(), app.endgameSearch.toString());
    expect(
      (loadAi('value-search:value=$_testNet') as BotAi).bot.ruleSchupf,
      isTrue,
    );
    // The former bots keep schupf v5 unless asked.
    expect((loadAi('v10') as BotAi).bot.ruleSchupf, isFalse);
    expect((loadAi('v10:schupf=rule') as BotAi).bot.ruleSchupf, isTrue);
    final net = (loadAi('v11:schupf=net') as BotAi).bot;
    expect(net.ruleSchupf, isFalse);
    expect(net.schupf, isNotNull);
  });

  test('tichu=X: the Small Tichu threshold, for calls and the rule pass', () {
    expect(
      (loadAi('v11') as BotAi).bot.calls.tichuThreshold,
      DefaultTichuCallStrategy.strengthThreshold,
    );
    final lower = (loadAi('v11:tichu=-0.2') as BotAi).bot.calls;
    expect(lower.tichuThreshold, -0.2);
    expect(
      lower.tichuThresholdVsCall,
      DefaultTichuCallStrategy.strengthThresholdVsCall,
    );
    expect(
      (loadAi('v11:schupf=net,tichu=0.3') as BotAi).bot.calls.tichuThreshold,
      0.3,
    );
    expect(() => loadAi('v11:tichu=low'), throwsFormatException);
    expect(() => loadAi('heuristic:tichu=0'), throwsFormatException);
  });

  test('tichu-actor and grand-actor: learned calls, the search kept', () {
    final dir = Directory.systemTemp.createTempSync('call_actor_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/actor.safetensors';
    File(path).writeAsBytesSync(
      mlpSafetensors(
        [callFeatureCount, 1],
        [Float32List(callFeatureCount)],
        [Float32List(1)],
        metadata: {TichuCallActor.marginWeightKey: '5.0'},
      ),
    );
    final both =
        (loadAi('v11:tichu-actor=$path,grand-actor=$path') as BotAi).bot;
    expect(both.tichuActor!.marginWeight, 5);
    expect(both.grandActor, isNotNull);
    expect(both.endgameSearch, isNotNull);
    final one = (loadAi('v11:grand-actor=$path') as BotAi).bot;
    expect(one.tichuActor, isNull);
    expect(one.grandActor, isNotNull);
    expect(one.callSampling, isNull);
    final random = Random(1);
    final drawn =
        (loadAi('v11:grand-actor=$path', callSampling: random) as BotAi).bot;
    expect(drawn.callSampling, same(random));
    expect(drawn.endgameSearch, isNotNull);
  });

  test('schupf-net: passes with that net, the search reads no promise', () {
    final dir = Directory.systemTemp.createTempSync('schupf_net_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/net.safetensors';
    File(path).writeAsBytesSync(
      mlpSafetensors(
        [SchupfNet.inputs, SchupfNet.outputs],
        [Float32List(SchupfNet.inputs * SchupfNet.outputs)],
        [Float32List(SchupfNet.outputs)],
      ),
    );
    final bot = (loadAi('v11:schupf-net=$path') as BotAi).bot;
    expect(bot.convention, PartnerConvention.none);
    final agent = bot.build('p1') as SmartAiAgent;
    expect(agent.schupfStrategy, isA<SchupfNet>());
    expect(agent.endgameSearch!.partnerConvention, PartnerConvention.none);
    expect(
      () => loadAi('v11:schupf=rule,schupf-net=$path'),
      throwsFormatException,
    );
  });

  test('value-search: the whole round, value-net leaves', () {
    final ai = loadAi('value-search:value=$_testNet,leaf=3,budget=20') as BotAi;
    expect(ai.search!.value, isA<TransformerLeafEvaluator>());
    final search = ai.bot.endgameSearch!;
    expect(search.maxCards, 14);
    expect(search.leafAfter, 3);
    expect(search.halvingBudget, 20);
  });

  test('value-search with play=: the transformer play net chooses', () {
    final ai =
        loadAi('value-search:value=$_testNet,play=$_testPlayNet') as BotAi;
    final agent = ai.bot.build('p1') as SmartAiAgent;
    expect(agent.playSelectionStrategy, isA<TransformerPlayStrategy>());
    expect(agent.endgameSearch, isNotNull);
  });

  test('belief=: the search weights its worlds with that belief net', () {
    final ai = loadAi('v11:belief=${ShippedBots.beliefAsset}') as BotAi;
    expect(ai.search!.belief, isNotNull);
    // The shipped belief has the structure heads the shipped sampler reads.
    expect(ai.search!.belief!.hasStructure, isTrue);
    expect(ai.bot.ruleSchupf, isTrue);
    expect(() => loadAi('heuristic:belief=x'), throwsFormatException);
  });

  test('net=: that play net plays, in place of the shipped one', () {
    const net = 'test/fixtures/belief_input_play_net.safetensors';
    for (final spec in ['v10', 'v11', 'value-search:value=$_testNet']) {
      expect((loadAi(spec) as BotAi).bot.play!.belief, isNull);
      final ai = loadAi('$spec${spec.contains(':') ? ',' : ':'}net=$net');
      expect((ai as BotAi).bot.play!.belief, isNotNull);
    }
    expect(() => loadAi('heuristic:net=$net'), throwsFormatException);
  });

  test('sampler= picks how the search deals its worlds', () {
    // Without the option each AI keeps its own: v11's is the shipped one.
    expect(
      (loadAi('v11') as BotAi).bot.endgameSearch!.sampler,
      WorldSampler.structured,
    );
    expect(
      (loadAi('v10') as BotAi).bot.endgameSearch!.sampler,
      WorldSampler.sequential,
    );
    expect(
      (loadAi(
        'value-search:value=$_testNet',
      ) as BotAi).bot.endgameSearch!.sampler,
      WorldSampler.structured,
    );
    expect(
      (loadAi('v11:sampler=sequential') as BotAi).bot.endgameSearch!.sampler,
      WorldSampler.sequential,
    );
    final ai = loadAi('v11:sampler=matched') as BotAi;
    expect(
      ai.bot.endgameSearch.toString(),
      ShippedBots.valueSearch
          .copyWith(sampler: WorldSampler.matched)
          .toString(),
    );
    expect(
      (loadAi(
        'v11:schupf=net,sampler=matched',
      ) as BotAi).bot.endgameSearch!.sampler,
      WorldSampler.matched,
    );
    expect(
      (loadAi('v10:sampler=matched') as BotAi).bot.endgameSearch!.sampler,
      WorldSampler.matched,
    );
    expect(
      (loadAi(
        'value-search:value=$_testNet,sampler=structured',
      ) as BotAi).bot.endgameSearch!.sampler,
      WorldSampler.structured,
    );
    expect(() => loadAi('v11:sampler=exact'), throwsFormatException);
    expect(() => loadAi('heuristic:sampler=matched'), throwsFormatException);
  });

  test('bad specs are refused', () {
    expect(() => loadAi('v99'), throwsFormatException);
    expect(() => loadAi('v10:leaf=3'), throwsFormatException);
    expect(() => loadAi('value-search'), throwsFormatException);
    expect(() => loadAi('value-search:$_testNet'), throwsFormatException);
    expect(
      () => loadAi('value-search:value=$_testNet,leaf=1O'),
      throwsFormatException,
    );
  });

  group('requireBuiltFrom', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('bridge'));
    tearDown(() => dir.deleteSync(recursive: true));

    File file(String name, String text) =>
        File('${dir.path}/$name')..writeAsStringSync(text);

    test('accepts a bridge built from the current source', () {
      final source = file('source.rs', 'fn main() {}');
      expect(
        () => requireBuiltFrom(file('built.rs', 'fn main() {}'), source),
        returnsNormally,
      );
    });

    test('refuses a bridge built from an older source', () {
      final source = file('source.rs', 'fn main() { new() }');
      expect(
        () => requireBuiltFrom(file('built.rs', 'fn main() {}'), source),
        throwsFormatException,
      );
    });

    test('refuses a bridge whose source copy is missing', () {
      final source = file('source.rs', 'fn main() {}');
      expect(
        () => requireBuiltFrom(File('${dir.path}/built.rs'), source),
        throwsFormatException,
      );
    });
  });
}
