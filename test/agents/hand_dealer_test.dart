import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/hand_dealer.dart';
import 'package:tichu/agents/nn/belief_transformer.dart';
import 'package:tichu/agents/nn/move_encoder.dart';
import 'package:tichu/agents/nn/safetensors.dart';

/// `rl/value/belief_fixture.py`: a small random belief net with a hand head,
/// and rows with the true holders and PyTorch's nats of them.
const _fixture = 'test/fixtures/belief_transformer_test_net';

void main() {
  test('the odds of the true hands match PyTorch on every row', () {
    final file = Safetensors.parse(
      File('$_fixture.safetensors').readAsBytesSync(),
    );
    final net = BeliefTransformer.read(file);
    final head = HandHead.read(file)!;
    final rows = (jsonDecode(File('$_fixture.json').readAsStringSync()) as List)
        .cast<Map<String, dynamic>>();
    for (final (i, row) in rows.indexed) {
      final belief = net.run(
        Float64List.fromList([
          for (final x in row['s'] as List) (x as num).toDouble(),
        ]),
        MoveSequence([
          for (final move in row['moves'] as List) (move as List).cast<int>(),
        ], (row['playedAt'] as List).cast<int>()),
      );
      expect(
        head.nats(belief, (row['holders'] as List).cast<int>(), [
          for (final at in (row['playedAt'] as List).cast<int>())
            if (at < -1) -2 - at else -1,
        ]),
        closeTo(row['nats'] as num, 5e-2),
        reason: 'row $i',
      );
    }
  });
}
