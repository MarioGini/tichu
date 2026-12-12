import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/game_play_controller.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import '../utils/test_game_fixtures.dart';

void main() {
  group('GamePlayController', () {
    final controller = GamePlayController();

    group('retargetSuggestedSelection', () {
      Card c(CardFace face, CardColor color) => Card(face, color);
      final phoenix = Card(CardFace.phoenix, CardColor.special);

      PlayerSnapshot following(TichuTurn trick, List<Card> hand) =>
          buildPlayerSnapshot(
            currentPlayerId: testHumanId,
            hand: hand,
            deck: DeckState(trick, CardFace.none),
          );

      test('a tapped card replaces a suggested single', () {
        final hand = [
          c(CardFace.five, CardColor.red),
          c(CardFace.nine, CardColor.blue),
          c(CardFace.king, CardColor.green),
        ];
        final snapshot = following(
          TichuTurn(TurnType.single, [c(CardFace.four, CardColor.black)]),
          hand,
        );

        final selection = controller.retargetSuggestedSelection(
          snapshot: snapshot,
          hand: hand,
          suggested: {0},
          tapped: 2,
        );

        expect(selection, {2});
      });

      test('tapping a card of another pair switches to that pair', () {
        final hand = [
          c(CardFace.five, CardColor.red),
          c(CardFace.five, CardColor.blue),
          c(CardFace.jack, CardColor.green),
          c(CardFace.jack, CardColor.black),
        ];
        final snapshot = following(
          TichuTurn(TurnType.pair, [
            c(CardFace.four, CardColor.black),
            c(CardFace.four, CardColor.red),
          ]),
          hand,
        );

        final selection = controller.retargetSuggestedSelection(
          snapshot: snapshot,
          hand: hand,
          suggested: {0, 1},
          tapped: 3,
        );

        expect(selection, {2, 3});
      });

      test('a lone card is paired with the Phoenix', () {
        final hand = [
          c(CardFace.five, CardColor.red),
          c(CardFace.five, CardColor.blue),
          c(CardFace.queen, CardColor.green),
          phoenix,
        ];
        final snapshot = following(
          TichuTurn(TurnType.pair, [
            c(CardFace.four, CardColor.black),
            c(CardFace.four, CardColor.red),
          ]),
          hand,
        );

        final selection = controller.retargetSuggestedSelection(
          snapshot: snapshot,
          hand: hand,
          suggested: {0, 1},
          tapped: 2,
        );

        expect(selection, {2, 3});
      });

      test('a card without a partner is selected alone', () {
        final hand = [
          c(CardFace.five, CardColor.red),
          c(CardFace.five, CardColor.blue),
          c(CardFace.queen, CardColor.green),
        ];
        final snapshot = following(
          TichuTurn(TurnType.pair, [
            c(CardFace.four, CardColor.black),
            c(CardFace.four, CardColor.red),
          ]),
          hand,
        );

        final selection = controller.retargetSuggestedSelection(
          snapshot: snapshot,
          hand: hand,
          suggested: {0, 1},
          tapped: 2,
        );

        expect(selection, {2});
      });

      test('a pair too low to play leaves the tapped card alone', () {
        final hand = [
          c(CardFace.two, CardColor.red),
          c(CardFace.two, CardColor.blue),
          c(CardFace.queen, CardColor.green),
          c(CardFace.queen, CardColor.black),
        ];
        final snapshot = following(
          TichuTurn(TurnType.pair, [
            c(CardFace.four, CardColor.black),
            c(CardFace.four, CardColor.red),
          ]),
          hand,
        );

        final selection = controller.retargetSuggestedSelection(
          snapshot: snapshot,
          hand: hand,
          suggested: {2, 3},
          tapped: 0,
        );

        expect(selection, {0});
      });
    });

    test('resolveSelectedTurn returns null for empty selection', () {
      final snapshot = buildPlayerSnapshot(currentPlayerId: testHumanId);

      final resolved = controller.resolveSelectedTurn(
        snapshot: snapshot,
        selectedCards: const [],
        hand: snapshot.hand,
      );

      expect(resolved, isNull);
    });

    test('resolveSelectedTurn returns turn for legal selected single', () {
      final card = Card(CardFace.ace, CardColor.green);
      final snapshot = buildPlayerSnapshot(
        currentPlayerId: testHumanId,
        hand: [card],
        deck: DeckState(TichuTurn(TurnType.empty, const []), CardFace.none),
      );

      final resolved = controller.resolveSelectedTurn(
        snapshot: snapshot,
        selectedCards: [card],
        hand: snapshot.hand,
      );

      expect(resolved, isNotNull);
      expect(resolved!.type, TurnType.single);
    });

    test('canPlaySelected is false when not human turn', () {
      final card = Card(CardFace.ace, CardColor.green);
      final snapshot = buildPlayerSnapshot(
        currentPlayerId: testOpponentLeftId,
        hand: [card],
      );

      final canPlay = controller.canPlaySelected(
        snapshot: snapshot,
        humanId: testHumanId,
        hand: snapshot.hand,
        selectedCards: [card],
        schupfAckPending: false,
      );

      expect(canPlay, isFalse);
    });

    test('canPlaySelected is true for legal selected turn on human turn', () {
      final card = Card(CardFace.ace, CardColor.green);
      final snapshot = buildPlayerSnapshot(
        currentPlayerId: testHumanId,
        hand: [card],
        deck: DeckState(TichuTurn(TurnType.empty, const []), CardFace.none),
      );

      final canPlay = controller.canPlaySelected(
        snapshot: snapshot,
        humanId: testHumanId,
        hand: snapshot.hand,
        selectedCards: [card],
        schupfAckPending: false,
      );

      expect(canPlay, isTrue);
    });

    test('canPlayAny is false when no legal response exists', () {
      final snapshot = buildPlayerSnapshot(
        currentPlayerId: testHumanId,
        hand: [Card(CardFace.two, CardColor.green)],
        deck: DeckState(
          TichuTurn(TurnType.single, [
            Card(CardFace.dragon, CardColor.special),
          ]),
          CardFace.none,
        ),
      );

      final canPlayAny = controller.canPlayAny(
        snapshot: snapshot,
        humanId: testHumanId,
        hand: snapshot.hand,
        schupfAckPending: false,
      );

      expect(canPlayAny, isFalse);
    });

    test('canPass is false when active wish can be fulfilled', () {
      final ace = Card(CardFace.ace, CardColor.green);
      final snapshot = buildPlayerSnapshot(
        currentPlayerId: testHumanId,
        hand: [ace],
        deck: DeckState(
          TichuTurn(TurnType.single, [Card(CardFace.king, CardColor.red)]),
          CardFace.ace,
        ),
      );

      final canPass = controller.canPass(
        snapshot: snapshot,
        humanId: testHumanId,
        hand: snapshot.hand,
        schupfAckPending: false,
      );

      expect(canPass, isFalse);
    });

    test('canPass is true when active wish cannot be fulfilled', () {
      final ace = Card(CardFace.ace, CardColor.green);
      final snapshot = buildPlayerSnapshot(
        currentPlayerId: testHumanId,
        hand: [ace],
        deck: DeckState(
          TichuTurn(TurnType.single, [
            Card(CardFace.dragon, CardColor.special),
          ]),
          CardFace.ace,
        ),
      );

      final canPass = controller.canPass(
        snapshot: snapshot,
        humanId: testHumanId,
        hand: snapshot.hand,
        schupfAckPending: false,
      );

      expect(canPass, isTrue);
    });

    test('shouldAutoSelectFinisher is true when full hand is a legal turn', () {
      final fullHouseHand = [
        Card(CardFace.five, CardColor.green),
        Card(CardFace.five, CardColor.red),
        Card(CardFace.five, CardColor.black),
        Card(CardFace.king, CardColor.blue),
        Card(CardFace.king, CardColor.green),
      ];
      final snapshot = buildPlayerSnapshot(
        currentPlayerId: testHumanId,
        hand: fullHouseHand,
        deck: DeckState(TichuTurn(TurnType.empty, const []), CardFace.none),
      );

      final shouldAutoSelect = controller.shouldAutoSelectFinisher(
        snapshot: snapshot,
        humanId: testHumanId,
        hand: snapshot.hand,
        schupfAckPending: false,
        hasSelectedCards: false,
      );

      expect(shouldAutoSelect, isTrue);
    });

    test('shouldAutoSelectFinisher is false when selection already exists', () {
      final snapshot = buildPlayerSnapshot(
        currentPlayerId: testHumanId,
        hand: [Card(CardFace.ace, CardColor.green)],
      );

      final shouldAutoSelect = controller.shouldAutoSelectFinisher(
        snapshot: snapshot,
        humanId: testHumanId,
        hand: snapshot.hand,
        schupfAckPending: false,
        hasSelectedCards: true,
      );

      expect(shouldAutoSelect, isFalse);
    });

    test(
      'cardIndicesInHand matches phoenix regardless of dynamic play value',
      () {
        final hand = [Card(CardFace.phoenix, CardColor.special)];

        final indices = controller.cardIndicesInHand(hand, [
          const Card.phoenix(13.5),
        ]);

        expect(indices, {0});
      },
    );
  });
}
