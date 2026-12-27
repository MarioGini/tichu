import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/game_play_controller.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import '../utils/cards.dart';
import '../utils/test_game_fixtures.dart';

void main() {
  group('GamePlayController', () {
    const controller = GamePlayController();

    test('firstPlayableBomb is the first bomb that goes on the trick', () {
      List<Card>? bomb(String trick, String hand) => controller
          .firstPlayableBomb(
            DeckState(getTurn(cards(trick)), CardFace.none),
            cards(hand),
          )
          ?.cards;
      expect(bomb('Ab', '9b 9g 9r 9u 2r'), cards('9u 9r 9g 9b'));
      expect(bomb('10b 10g 10r 10u', '9b 9g 9r 9u 2r'), isNull);
      expect(bomb('Ab', '9b 9g 9r 2r'), isNull);
    });

    group('selectionAfterTap', () {
      Card c(CardFace face, CardColor color) => Card(face, color);
      final phoenix = Card(CardFace.phoenix, CardColor.special);

      PlayerSnapshot following(TichuTurn trick, List<Card> hand) =>
          buildPlayerSnapshot(
            currentPlayerId: testHumanId,
            hand: hand,
            deck: DeckState(trick, CardFace.none),
          );

      Set<int> tap(
        PlayerSnapshot snapshot,
        List<Card> hand,
        Set<int> selected,
        int tapped,
      ) => controller.selectionAfterTap(
        snapshot: snapshot,
        humanId: testHumanId,
        hand: hand,
        selected: selected,
        tapped: tapped,
        schupfAckPending: false,
      );

      final lowPair = TichuTurn(TurnType.pair, [
        c(CardFace.four, CardColor.black),
        c(CardFace.four, CardColor.red),
      ]);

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

        final selection = tap(snapshot, hand, {0}, 2);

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

        final selection = tap(snapshot, hand, {0, 1}, 3);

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

        final selection = tap(snapshot, hand, {0, 1}, 2);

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

        final selection = tap(snapshot, hand, {0, 1}, 2);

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

        final selection = tap(snapshot, hand, {2, 3}, 0);

        expect(selection, {0});
      });

      test('a tap on an empty selection picks the pair', () {
        final hand = [
          c(CardFace.five, CardColor.red),
          c(CardFace.nine, CardColor.blue),
          c(CardFace.nine, CardColor.green),
        ];

        expect(tap(following(lowPair, hand), hand, {}, 1), {1, 2});
      });

      test('a natural pair is preferred over the Phoenix', () {
        final hand = [
          c(CardFace.nine, CardColor.blue),
          phoenix,
          c(CardFace.nine, CardColor.green),
        ];

        expect(tap(following(lowPair, hand), hand, {}, 0), {0, 2});
      });

      test('another card of the selected rank is added for a bomb', () {
        final hand = [
          c(CardFace.nine, CardColor.blue),
          c(CardFace.nine, CardColor.green),
          c(CardFace.nine, CardColor.red),
        ];

        expect(tap(following(lowPair, hand), hand, {0, 1}, 2), {0, 1, 2});
      });

      test('a selection that is not a play yet is extended', () {
        final hand = [
          c(CardFace.five, CardColor.red),
          c(CardFace.nine, CardColor.blue),
          c(CardFace.nine, CardColor.green),
        ];

        expect(tap(following(lowPair, hand), hand, {0}, 1), {0, 1});
      });

      test('a tap when leading adds the card', () {
        final hand = [
          c(CardFace.nine, CardColor.blue),
          c(CardFace.nine, CardColor.green),
        ];
        final snapshot = following(TichuTurn(TurnType.empty, const []), hand);

        expect(tap(snapshot, hand, {}, 0), {0});
      });

      test("a tap on another player's turn adds the card", () {
        final hand = [
          c(CardFace.nine, CardColor.blue),
          c(CardFace.nine, CardColor.green),
        ];
        final snapshot = buildPlayerSnapshot(
          currentPlayerId: 'someone-else',
          hand: hand,
          deck: DeckState(lowPair, CardFace.none),
        );

        expect(tap(snapshot, hand, {}, 0), {0});
      });

      test('a card above the selected straight slides it up', () {
        final hand = [
          c(CardFace.three, CardColor.red),
          c(CardFace.four, CardColor.blue),
          c(CardFace.five, CardColor.green),
          c(CardFace.six, CardColor.black),
          c(CardFace.seven, CardColor.red),
          c(CardFace.eight, CardColor.blue),
        ];
        final snapshot = following(
          TichuTurn(TurnType.straight, [
            c(CardFace.two, CardColor.red),
            c(CardFace.three, CardColor.blue),
            c(CardFace.four, CardColor.green),
            c(CardFace.five, CardColor.black),
            c(CardFace.six, CardColor.red),
          ]),
          hand,
        );

        expect(tap(snapshot, hand, {}, 0), {0, 1, 2, 3, 4});
        expect(tap(snapshot, hand, {0, 1, 2, 3, 4}, 5), {1, 2, 3, 4, 5});
      });

      test("a card of another pair switches the full house's pair", () {
        final hand = [
          c(CardFace.three, CardColor.red),
          c(CardFace.three, CardColor.blue),
          c(CardFace.three, CardColor.green),
          c(CardFace.five, CardColor.black),
          c(CardFace.five, CardColor.red),
          c(CardFace.nine, CardColor.blue),
          c(CardFace.nine, CardColor.green),
        ];
        final snapshot = following(
          TichuTurn(TurnType.fullHouse, [
            c(CardFace.two, CardColor.red),
            c(CardFace.two, CardColor.blue),
            c(CardFace.two, CardColor.green),
            c(CardFace.four, CardColor.black),
            c(CardFace.four, CardColor.red),
          ]),
          hand,
        );

        expect(tap(snapshot, hand, {}, 3), {0, 1, 2, 3, 4});
        expect(tap(snapshot, hand, {0, 1, 2, 3, 4}, 6), {0, 1, 2, 5, 6});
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
