import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/auto_pass.dart';
import 'package:tichu/game/turn/tichu_data.dart';

Card _c(CardFace face, [CardColor color = CardColor.black]) =>
    Card(face, color);

TichuTurn _same(TurnType type, CardFace face, int count) => TichuTurn(type, [
  for (var i = 0; i < count; i++) _c(face, CardColor.values[i]),
]);

void main() {
  group('noHandCanBeat', () {
    test('a lead is never auto-passed', () {
      expect(noHandCanBeat(TichuTurn.invalid(), 1), isFalse);
      expect(noHandCanBeat(TichuTurn(TurnType.empty, const []), 1), isFalse);
      expect(noHandCanBeat(TichuTurn(TurnType.dog, const []), 1), isFalse);
    });

    test('too few cards for the combination and for a bomb', () {
      final straight = TichuTurn(TurnType.straight, [
        _c(CardFace.two),
        _c(CardFace.three),
        _c(CardFace.four),
        _c(CardFace.five),
        _c(CardFace.six),
      ]);
      expect(noHandCanBeat(straight, 3), isTrue);
      expect(noHandCanBeat(_same(TurnType.pair, CardFace.two, 2), 1), isTrue);
      expect(
        noHandCanBeat(_same(TurnType.triplet, CardFace.two, 3), 2),
        isTrue,
      );
    });

    test('a hand of four or more could hold a bomb', () {
      final straight = TichuTurn(TurnType.straight, [
        _c(CardFace.two),
        _c(CardFace.three),
        _c(CardFace.four),
        _c(CardFace.five),
        _c(CardFace.six),
      ]);
      expect(noHandCanBeat(straight, 4), isFalse);
      expect(
        noHandCanBeat(
          TichuTurn(TurnType.single, [_c(CardFace.dragon, CardColor.special)]),
          4,
        ),
        isFalse,
      );
    });

    test('a beatable combination in reach is not auto-passed', () {
      expect(
        noHandCanBeat(_same(TurnType.single, CardFace.ace, 1), 1),
        isFalse,
      );
      expect(noHandCanBeat(_same(TurnType.pair, CardFace.king, 2), 3), isFalse);
    });

    test('the top single, pair or triplet cannot be beaten without a bomb', () {
      final dragon = TichuTurn(TurnType.single, [
        _c(CardFace.dragon, CardColor.special),
      ]);
      expect(noHandCanBeat(dragon, 3), isTrue);
      expect(noHandCanBeat(_same(TurnType.pair, CardFace.ace, 2), 3), isTrue);
      expect(
        noHandCanBeat(_same(TurnType.triplet, CardFace.ace, 3), 3),
        isTrue,
      );
    });

    test('bombs fall only to longer or higher bombs', () {
      final kings = _same(TurnType.bomb, CardFace.king, 4);
      final aces = _same(TurnType.bomb, CardFace.ace, 4);
      expect(noHandCanBeat(kings, 3), isTrue);
      expect(noHandCanBeat(kings, 4), isFalse);
      expect(noHandCanBeat(aces, 4), isTrue);
      expect(noHandCanBeat(aces, 5), isFalse);
      final flush = TichuTurn(TurnType.bomb, [
        for (final face in [
          CardFace.ten,
          CardFace.jack,
          CardFace.queen,
          CardFace.king,
          CardFace.ace,
        ])
          _c(face, CardColor.red),
      ]);
      expect(noHandCanBeat(flush, 5), isTrue);
      expect(noHandCanBeat(flush, 6), isFalse);
    });
  });
}
