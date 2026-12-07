import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/agents/nn/play_transformer.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import 'ai_test_fixtures.dart';

/// `rl/play_fixtures.py`: a small random play net, and rows (state
/// features, beliefs, actions) with the values PyTorch computes.
const _net = 'test/fixtures/play_transformer_test_net.safetensors';
const _rows = 'test/fixtures/play_transformer_test_net.json';

Float64List _floats(Object? list) => Float64List.fromList([
  for (final x in (list! as List).cast<num>()) x.toDouble(),
]);

void main() {
  final belief = BeliefModel(
    LoadedNet.fromBytes(File(ShippedBots.beliefAsset).readAsBytesSync())
        .network,
  );
  final net = PlayTransformer.fromSafetensorsBytes(
    File(_net).readAsBytesSync(),
    belief: belief,
  );
  final rows = (jsonDecode(File(_rows).readAsStringSync()) as List)
      .cast<Map<String, dynamic>>();

  test('action values and the value head match PyTorch', () {
    expect(rows, hasLength(8));
    for (final (i, row) in rows.indexed) {
      final s = _floats(row['s']);
      final p = [for (final slot in row['p'] as List) _floats(slot)];
      final w = [for (final a in row['w'] as List) _floats(a)];
      final f = [for (final a in row['f'] as List) _floats(a)];
      final got = net.values(s, p, w, f);
      final want = _floats(row['values']);
      expect(got, hasLength(want.length));
      for (var a = 0; a < want.length; a++) {
        expect(got[a], closeTo(want[a], 1e-3), reason: 'row $i, action $a');
      }
      final (public, structures, where) = playInputs(net.trunk, s, p);
      final y = net.trunk.tokenStates(
        public,
        structures,
        where,
        allTokens: false,
      );
      final value = net.trunk.head(y[0]);
      final wantValue = _floats(row['value_outputs']);
      for (var k = 0; k < wantValue.length; k++) {
        expect(value[k], closeTo(wantValue[k], 1e-4), reason: 'row $i');
      }
    }
  });

  test('action tokens count the cards per rank token', () {
    final w = actionTokens([
      Card(CardFace.seven, CardColor.black),
      Card(CardFace.seven, CardColor.red),
      Card(CardFace.phoenix, CardColor.special),
    ]);
    expect(w[5], 0.5); // sevens: rank token 5 (2 is token 0)
    expect(w[actionTokenCount - 1], 0.25); // the specials token
    expect(w.reduce((a, b) => a + b), 0.75);
  });

  test('values every legal play and the pass of a real position', () {
    final strategy = TransformerPlayStrategy(net, aiTestSelfId);
    final snapshot = aiSnapshot(myHand: aiDefaultHand());
    final plays = [
      TichuTurn(TurnType.single, [aiDefaultHand().first]),
    ];
    final values = strategy.pointValues(snapshot, plays, canPass: true);
    expect(values, hasLength(2));
    expect(values.every((v) => v.isFinite), isTrue);
  });
}
