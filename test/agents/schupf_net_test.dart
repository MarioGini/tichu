import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/nn/policy_sampling.dart';
import 'package:tichu/agents/nn/schupf_net.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import 'ai_test_fixtures.dart';
import 'mlp_safetensors_fixture.dart';

/// A net whose scores are [wanted] (slot 0 left, 1 partner, 2 right)
/// whatever the hand.
SchupfNet _net(Map<(int, Card), double> wanted, {PolicySampling? sampling}) {
  final bias = Float32List(SchupfNet.outputs);
  for (final MapEntry(key: (slot, card), :value) in wanted.entries) {
    bias[slot * 56 + cardSlot(card)] = value;
  }
  final bytes = mlpSafetensors(
    [SchupfNet.inputs, SchupfNet.outputs],
    [Float32List(SchupfNet.inputs * SchupfNet.outputs)],
    [bias],
  );
  return SchupfNet(Mlp.fromSafetensorsBytes(bytes).$1, sampling: sampling);
}

void main() {
  final two = Card(CardFace.two, CardColor.black);
  final greenTwo = Card(CardFace.two, CardColor.green);
  final five = Card(CardFace.five, CardColor.red);
  final ace = Card(CardFace.ace, CardColor.blue);
  final dragon = Card(CardFace.dragon, CardColor.special);
  final hand = [two, greenTwo, five, ace, dragon];

  Future<SchupfAction> pass(Map<(int, Card), double> wanted) =>
      _net(wanted).selectSchupfCards(aiSnapshot(myHand: hand), aiSelf);

  test(
    'may pass even left and odd right, and a low card to the partner',
    () async {
      final action = await pass({(0, two): 1, (1, greenTwo): 1, (2, five): 1});
      expect(action.toLeft, two);
      expect(action.toPartner, greenTwo);
      expect(action.toRight, five);
    },
  );

  test('may give two cards of one rank to the opponents', () async {
    final action = await pass({(0, two): 1, (1, ace): 1, (2, greenTwo): 1});
    expect(action.toLeft, two);
    expect(action.toPartner, ace);
    expect(action.toRight, greenTwo);
  });

  test('a card passed left is gone for the partner', () async {
    final action = await pass({(0, ace): 1, (1, ace): 2, (1, dragon): 1});
    expect(action.toLeft, ace);
    expect(action.toPartner, dragon);
    expect({ace, dragon}.contains(action.toRight), isFalse);
  });

  test('with sampling the passes are drawn: three different cards', () async {
    final net = _net({
      (0, ace): log(4),
    }, sampling: PolicySampling(temperature: 1, random: Random(1)));
    var aces = 0;
    for (var i = 0; i < 400; i++) {
      final action = await net.selectSchupfCards(
        aiSnapshot(myHand: hand),
        aiSelf,
      );
      final cards = {action.toLeft, action.toPartner, action.toRight};
      expect(cards, hasLength(3));
      if (action.toLeft == ace) aces++;
    }
    // Weight 4 against 1 for each of the other four cards: half the time.
    expect(aces / 400, closeTo(0.5, 0.1));
  });

  test('features: hand, calls by seat, pairs', () {
    final cards = [
      two,
      greenTwo,
      Card(CardFace.two, CardColor.red),
      Card(CardFace.dog, CardColor.special),
    ];
    final f = SchupfNet.features(
      cards,
      aiSnapshot(myHand: cards, tichuCalls: {aiPartner: TichuCall.grandTichu}),
      aiSelf,
    );
    expect(f, hasLength(SchupfNet.inputs));
    expect(
      [
        for (var i = 0; i < f.length; i++)
          if (f[i] != 0) i,
      ],
      [0, 13, 26, 53, 58, 60, 73],
    );
  });

  test('refuses a net of another shape', () {
    expect(() => SchupfNet(Mlp(layerSizes: [232, 8, 1])), throwsArgumentError);
  });
}
