import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/game/turn/tichu_data.dart';

void main() {
  test('faceRank is the natural rank of every face', () {
    for (final face in CardFace.values) {
      final expected = switch (face) {
        CardFace.dragon ||
        CardFace.phoenix ||
        CardFace.dog ||
        CardFace.none => 0,
        _ => Card.getValue(face).toInt(),
      };
      expect(faceRank(face), expected, reason: '$face');
    }
  });
}
