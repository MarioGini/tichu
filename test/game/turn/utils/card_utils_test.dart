import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/utils/card_utils.dart';

void main() {
  group('uniformColor', () {
    test('uniformColorTest', () {
      final cards = <Card>[
        Card(CardFace.five, CardColor.red),
        Card(CardFace.jack, CardColor.red),
        Card(CardFace.king, CardColor.red),
      ];

      expect(uniformColor(cards), true);
    });
    test('nonUniformColorsTest', () {
      final cards = <Card>[
        Card(CardFace.five, CardColor.red),
        Card(CardFace.jack, CardColor.red),
        Card(CardFace.dog, CardColor.special),
      ];

      expect(uniformColor(cards), false);
    });

    test('singleCardIsUniform', () {
      expect(uniformColor([Card(CardFace.five, CardColor.red)]), true);
    });

    test('emptyListIsUniform', () {
      expect(uniformColor([]), true);
    });
  });
}
