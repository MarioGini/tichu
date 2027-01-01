import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/play_trunk.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/round_log.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/headless/native_trunk_kernel.dart';

import 'ai_test_fixtures.dart';

void main() {
  group('a deep play net scores like PyTorch (rl/ppo/deep_fixture.py)', () {
    final net = LoadedNet.fromBytes(
      File('test/fixtures/deep_play_test_net.safetensors').readAsBytesSync(),
    );
    final rows = (jsonDecode(
      File('test/fixtures/deep_play_test_net.json').readAsStringSync(),
    ) as List).cast<Map<String, dynamic>>();
    Float64List floats(Object? list) => Float64List.fromList([
      for (final x in (list! as List).cast<num>()) x.toDouble(),
    ]);

    void check(TrunkRunner runner, double tolerance) {
      for (final row in rows) {
        final inputs = Float64List(trunkInputCount)
          ..setAll(0, floats(row['s']));
        for (final i in (row['on'] as List).cast<int>()) {
          inputs[stateFeatureCount + i] = 1;
        }
        final want = floats(row['points']);
        final got = Float64List(want.length);
        net.network.prefixScorer(net.trunk!.dim)
          ..setPrefix(runner.run(inputs))
          ..scoreAll(floats(row['a']), want.length, got);
        final ofBase = Float64List(want.length);
        net.base!.prefixScorer(stateFeatureCount)
          ..setPrefix(floats(row['s']))
          ..scoreAll(floats(row['a']), want.length, ofBase);
        for (var i = 0; i < want.length; i++) {
          expect(
            (got[i] + ofBase[i]) * net.targetStd,
            closeTo(want[i], tolerance),
          );
        }
      }
    }

    test('in Dart', () => check(DartTrunkRunner.of(net.trunk!), 1e-3));

    test('in the native kernel, within bf16 rounding', () {
      final dir = Directory.systemTemp.createTempSync('trunk_kernel_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final lib = '${dir.path}/libmlp_kernel.so';
      final build = Process.runSync(
        'kernels/build_native.sh',
        const [],
        environment: {'OUT': lib},
      );
      expect(build.exitCode, 0, reason: '${build.stdout}\n${build.stderr}');
      check(NativeTrunkKernel.open(lib).runner(net.trunk!), 2);
    });
  });

  test('roundInputs: the latest move first, then received and passed', () {
    final nines = [
      Card(CardFace.nine, CardColor.green),
      Card(CardFace.nine, CardColor.red),
    ];
    final cards = [
      for (final face in [
        CardFace.two,
        CardFace.three,
        CardFace.four,
        CardFace.five,
        CardFace.six,
        CardFace.seven,
      ])
        Card(face, CardColor.blue),
    ];
    final lead = RoundLogEntry(
      seat: aiLeft,
      turn: getTurn(nines),
      trick: TichuTurn.of(TurnType.empty, Hand.empty, 0),
      trickWinner: null,
    );
    final pass = RoundLogEntry(
      seat: aiPartner,
      turn: TichuTurn.invalid,
      trick: getTurn(nines),
      trickWinner: aiLeft,
    );
    SchupfAction gives(int seat, List<Card> cards) => SchupfAction(
      playerId: aiTestPlayers[seat].id,
      toLeft: cards[0],
      toPartner: cards[1],
      toRight: cards[2],
    );
    final on = roundInputs(
      aiSnapshot(
        myHand: aiDefaultHand(),
        roundLog: [for (var i = 0; i < recentMoveLimit; i++) lead, pass],
        schupf: {
          aiSelf: gives(aiSelf, cards.sublist(0, 3)),
          aiPartner: gives(aiPartner, cards.sublist(3)),
        },
      ),
      aiSelf,
    );
    const second = recentMoveWidth;
    const received = recentMoveLimit * recentMoveWidth;
    expect(on.take(7), [
      aiPartner,
      5, // a pass
      second + aiLeft,
      second + 4, // a lead
      second + 6 + TurnType.pair.index,
      second + 6 + 10 + 9, // of nines
      second + 6 + 10 + 27 + 2, // two cards
    ]);
    expect(on, hasLength(2 + (recentMoveLimit - 1) * 5 + 4));
    expect(on.skip(on.length - 4), [
      received + CardKnowledge.slotCount + cardSlot(cards[4]),
      for (var k = 0; k < 3; k++)
        received + (3 + k) * CardKnowledge.slotCount + cardSlot(cards[k]),
    ]);
    expect(on.every((i) => i < roundInputCount), isTrue);
  });
}
