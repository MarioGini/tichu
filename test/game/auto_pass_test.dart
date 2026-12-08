import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/auto_pass.dart';
import 'package:tichu/game/turn/tichu_data.dart';

TichuTurn _same(TurnType type, CardFace face, int count) => TichuTurn(type, [
  for (var i = 0; i < count; i++) Card(face, CardColor.values[i]),
]);

final _straight = TichuTurn(TurnType.straight, [
  for (final face in [
    CardFace.two,
    CardFace.three,
    CardFace.four,
    CardFace.five,
    CardFace.six,
  ])
    Card(face, CardColor.black),
]);

void main() {
  group('holdsTooFewCards', () {
    test('a lead is never auto-passed', () {
      expect(holdsTooFewCards(TichuTurn.invalid(), 1), isFalse);
      expect(holdsTooFewCards(TichuTurn(TurnType.empty, const []), 1), isFalse);
      expect(holdsTooFewCards(TichuTurn(TurnType.dog, const []), 1), isFalse);
    });

    test('fewer cards than the trick and than a bomb', () {
      expect(holdsTooFewCards(_straight, 3), isTrue);
      expect(
        holdsTooFewCards(_same(TurnType.pair, CardFace.two, 2), 1),
        isTrue,
      );
      expect(
        holdsTooFewCards(_same(TurnType.bomb, CardFace.two, 4), 3),
        isTrue,
      );
    });

    test('four cards could hold a bomb', () {
      expect(holdsTooFewCards(_straight, 4), isFalse);
    });

    test('as many cards as the trick could beat it', () {
      expect(
        holdsTooFewCards(_same(TurnType.pair, CardFace.ace, 2), 2),
        isFalse,
      );
      expect(
        holdsTooFewCards(
          TichuTurn(TurnType.single, [
            Card(CardFace.dragon, CardColor.special),
          ]),
          1,
        ),
        isFalse,
      );
    });
  });

  test('autoPassDelay stays between 0.8 and 1.4 seconds', () {
    final random = Random(1);
    for (var i = 0; i < 200; i++) {
      final ms = autoPassDelay(random).inMilliseconds;
      expect(ms, inInclusiveRange(800, 1400));
    }
  });
}
