import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/halving_search.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/agents/nn/call_features.dart';
import 'package:tichu/agents/nn/play_transformer.dart';
import 'package:tichu/agents/nn/schupf_net.dart';
import 'package:tichu/agents/nn/tichu_call_actor.dart';
import 'package:tichu/agents/partner_convention.dart';
import 'package:tichu/agents/rule_schupf_strategy.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/agents/tichu_ai.dart';
import 'package:tichu/headless/ai_specs.dart';

import '../agents/mlp_safetensors_fixture.dart';

const _testNet = 'test/fixtures/value_transformer_test_net.safetensors';
const _testPlayNet = 'test/fixtures/play_transformer_test_net.safetensors';

void main() {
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
    final state = List<double>.filled(bot.play.network.inputSize, 1);
    expect(bot.play.network.predict(state), app.play.network.predict(state));
    final hand = List<double>.filled(SchupfNet.inputs, 1);
    expect(
      bot.schupfNet!.network.predictAll(hand),
      app.schupfNet!.network.predictAll(hand),
    );
  });

  test('other nets take the place of the shipped ones', () {
    final dir = Directory.systemTemp.createTempSync('nets_');
    addTearDown(() => dir.deleteSync(recursive: true));
    String net(String name, int inputs, int outputs) {
      final path = '${dir.path}/$name.safetensors';
      File(path).writeAsBytesSync(
        mlpSafetensors(
          [inputs, outputs],
          [Float32List(inputs * outputs)],
          [Float32List(outputs)],
          metadata: {TichuCallActor.marginWeightKey: '5.0'},
        ),
      );
      return path;
    }

    final calls = net('calls', callFeatureCount, 1);
    final schupf = net('schupf', SchupfNet.inputs, SchupfNet.outputs);
    const play = 'test/fixtures/belief_input_play_net.safetensors';
    final ai = loadAi(
      'v12:net=$play,schupf-net=$schupf,tichu-actor=$calls,'
      'grand-actor=$calls,value=$_testNet,'
      'belief=${ShippedBots.beliefAsset}',
    ) as BotAi;
    expect(ai.bot.play.belief, isNotNull);
    expect(ai.bot.schupfNet!.network.layerSizes, hasLength(2));
    expect(ai.bot.tichuActor!.marginWeight, 5);
    expect(ai.bot.grandActor!.marginWeight, 5);
    expect(ai.search!.value, isA<TransformerLeafEvaluator>());
    // The structure heads the shipped sampler reads.
    expect(ai.search!.belief!.hasStructure, isTrue);
  });

  test('play=: the transformer play net chooses, with the search', () {
    final agent = (loadAi('v12:play=$_testPlayNet') as BotAi).bot.build('p1');
    expect(agent.playPolicy, isA<TransformerPlayStrategy>());
    expect(agent.endgameSearch, isNotNull);
  });

  test('schupf=rule: the 2+HC Odd passes, whose promise the search reads', () {
    final bot = (loadAi('v12:schupf=rule') as BotAi).bot;
    expect(bot.schupfNet, isNull);
    expect(bot.convention, RuleSchupfStrategy.convention);
    expect((loadAi('v12') as BotAi).bot.convention, PartnerConvention.none);
  });

  test('search settings', () {
    final bot = (loadAi(
      'v12:budget=20,leaf=3,cards=6,sampler=matched,prior=points,pw=2',
    ) as BotAi).bot;
    expect(
      bot.endgameSearch.toString(),
      ShippedBots.valueSearch
          .copyWith(
            halvingBudget: 20,
            leafAfter: 3,
            maxCards: 6,
            sampler: WorldSampler.matched,
            priorScale: PriorScale.points,
            priorWeight: 2,
          )
          .toString(),
    );
  });

  test('bad specs are refused', () {
    for (final spec in [
      'v99',
      'v12:$_testNet',
      'v12:leaf=1O',
      'v12:sampler=exact',
      'v12:schupf=net',
      'v12:tichu=0',
    ]) {
      expect(() => loadAi(spec), throwsFormatException, reason: spec);
    }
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
