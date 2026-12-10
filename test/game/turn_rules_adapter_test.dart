import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn_rules_adapter.dart';

void main() {
  group('TurnRulesAdapter', () {
    final adapter = TurnRulesAdapter();

    test('firstPlayableBomb returns a bomb that can beat current turn', () {
      final deck = DeckState(
        TichuTurn(TurnType.single, [Card(CardFace.ace, CardColor.green)]),
        CardFace.none,
      );
      final hand = [
        Card(CardFace.ten, CardColor.green),
        Card(CardFace.ten, CardColor.red),
        Card(CardFace.ten, CardColor.blue),
        Card(CardFace.ten, CardColor.black),
      ];

      final playable = adapter.firstPlayableBomb(deck, hand);

      expect(playable, isNotNull);
      expect(playable!.type, TurnType.bomb);
    });
  });
}
