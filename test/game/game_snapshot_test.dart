import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import '../utils/test_game_fixtures.dart';
import 'engine_test_fixtures.dart';

void main() {
  group('GameSnapshot.viewOf', () {
    test('hides opponents hands and exposes counts', () {
      final state = fxState(phase: GamePhase.play);
      final snapshot = GameSnapshot.of(state);
      final playerView = snapshot.viewOf(0);

      expect(playerView.hand, hasLength(1));
      expect(playerView.opponentCardCounts[testOpponentLeftId], 1);
      expect(playerView.opponentCardCounts[testOpponentPartnerId], 1);
      expect(playerView.opponentCardCounts[testOpponentRightId], 1);
    });

    test('works out the bomb flags for its player', () {
      final bomb = [
        for (final color in CardColor.values.take(4))
          fxCard(CardFace.nine, color),
      ];
      final hands = [
        bomb,
        [fxCard(CardFace.three, CardColor.red)],
        [fxCard(CardFace.four, CardColor.red)],
        [fxCard(CardFace.five, CardColor.red)],
      ];
      PlayerSnapshot view(int currentSeat, {DeckState? deck, int of = 0}) =>
          GameSnapshot.of(
            fxState(
              phase: GamePhase.play,
              currentSeat: currentSeat,
              hands: hands,
              deck: deck,
            ),
          ).viewOf(of);
      final trick = DeckState(
        getTurn([fxCard(CardFace.six, CardColor.red)]),
        CardFace.none,
      );

      expect(view(0).hasBombInHand, isTrue);
      expect(view(0).canBomb, isTrue);
      // Off turn, a bomb may only interrupt a trick in progress.
      expect(view(1).canBomb, isFalse);
      expect(view(1, deck: trick).canBomb, isTrue);
      final opponent = view(0, deck: trick, of: 1);
      expect(opponent.hasBombInHand, isFalse);
      expect(opponent.canBomb, isFalse);
    });
  });
}
