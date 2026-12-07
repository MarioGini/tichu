import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/legal_play_guard.dart';
import 'package:tichu/game/turn/move_generator.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/wish_logic.dart';

void main() {
  test('filterMoveGeneratorTurns keeps exactly the turns obeying the wish', () {
    final deck = [
      for (final color in CardColor.values.take(4))
        for (final face in CardFace.values.sublist(2, 15)) Card(face, color),
      Card(CardFace.dragon, CardColor.special),
      Card(CardFace.phoenix, CardColor.special),
      Card(CardFace.dog, CardColor.special),
    ];
    final random = Random(3);
    var checked = 0;
    for (var i = 0; i < 400; i++) {
      deck.shuffle(random);
      final hand = deck.sublist(0, 4 + random.nextInt(11));
      final rest = deck.sublist(hand.length);
      final wish = CardFace.values[2 + random.nextInt(13)];
      final lead = random.nextBool();
      final trick = lead
          ? TichuTurn.invalid()
          : TichuTurn(TurnType.single, [
              rest.firstWhere((c) => c.color != CardColor.special),
            ]);
      final state = DeckState(trick, wish);
      final turns = generateLegalTurns(state, hand);
      final expected = [
        for (final turn in turns)
          if (!mahJong(state, turn, hand)) turn,
      ];
      expect(
        LegalPlayGuard.filterMoveGeneratorTurns(
          deck: state,
          hand: hand,
          moveGeneratorTurns: turns,
        ),
        expected,
      );
      if (expected.length != turns.length) checked++;
    }
    expect(checked, greaterThan(10)); // the wish did remove turns
  });
}
