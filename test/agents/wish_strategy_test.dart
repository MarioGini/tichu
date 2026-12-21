import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/wish_strategy.dart';
import 'package:tichu/game/card_identifiers.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import 'ai_test_fixtures.dart';

/// A snapshot where the other players hold every card that is neither in
/// [hand] nor in [played].
GameSnapshot _snapshot(List<Card> hand, {List<Card> played = const []}) {
  final others = [
    for (final card in cardIdentifiers.values)
      if (!hand.contains(card) && !played.contains(card)) card,
  ];
  return aiSnapshot(
    myHand: hand,
    otherHands: {
      aiTestLeftId: others,
      aiTestPartnerId: const [],
      aiTestRightId: const [],
    },
  );
}

List<Card> _allOf(CardFace face) => [
  for (final color in [
    CardColor.green,
    CardColor.blue,
    CardColor.black,
    CardColor.red,
  ])
    Card(face, color),
];

SchupfAction _passed({
  required Card toLeft,
  required Card toPartner,
  required Card toRight,
}) => SchupfAction(
  playerId: aiTestSelfId,
  toLeft: toLeft,
  toPartner: toPartner,
  toRight: toRight,
);

void main() {
  const strategy = DefaultWishStrategy();
  final mahJong = [Card(CardFace.mahJong, CardColor.special)];

  CardFace wish(
    List<Card> hand, {
    List<Card> played = const [],
    SchupfAction? passed,
  }) => strategy.selectWish(
    _snapshot(hand, played: played),
    aiTestSelfId,
    hand,
    aiEmptyDeck(),
    passed: passed,
  );

  final sevenToLeft = _passed(
    toLeft: Card(CardFace.seven, CardColor.red),
    toPartner: Card(CardFace.ace, CardColor.green),
    toRight: Card(CardFace.four, CardColor.blue),
  );

  group('DefaultWishStrategy', () {
    test('wishes the card passed to the next opponent', () {
      expect(wish(mahJong, passed: sevenToLeft), CardFace.seven);
    });

    test('then the card passed to the other opponent', () {
      expect(
        wish(
          mahJong,
          passed: sevenToLeft,
          played: [Card(CardFace.seven, CardColor.red)],
        ),
        CardFace.four,
      );
    });

    test('skips a passed card that is played, as in the latest game', () {
      // The bot had passed a three to an opponent and wished it after all
      // four threes were played.
      final passed = _passed(
        toLeft: Card(CardFace.three, CardColor.blue),
        toPartner: Card(CardFace.ace, CardColor.green),
        toRight: Card(CardFace.two, CardColor.green),
      );
      expect(
        wish(
          mahJong,
          passed: passed,
          played: [..._allOf(CardFace.three), ..._allOf(CardFace.two)],
        ),
        // The ace is with the partner.
        CardFace.king,
      );
    });

    test('never wishes the face of a card the partner holds', () {
      // Both cards passed to the opponents are played; the ace passed to
      // the partner is not.
      expect(
        wish(
          mahJong,
          passed: sevenToLeft,
          played: [
            Card(CardFace.seven, CardColor.red),
            Card(CardFace.four, CardColor.blue),
          ],
        ),
        CardFace.king,
      );
    });

    test('falls back to the highest face missing from the hand', () {
      final hand = [
        Card(CardFace.ace, CardColor.red),
        Card(CardFace.king, CardColor.blue),
      ];
      expect(wish(hand), CardFace.queen);
    });

    test('skips high faces that are all played', () {
      final hand = [Card(CardFace.king, CardColor.red)];
      expect(wish(hand, played: _allOf(CardFace.ace)), CardFace.queen);
    });

    test('goes below ten when no high face is left', () {
      final hand = [
        Card(CardFace.ace, CardColor.red),
        Card(CardFace.king, CardColor.blue),
        Card(CardFace.queen, CardColor.green),
        Card(CardFace.jack, CardColor.black),
        Card(CardFace.ten, CardColor.red),
      ];
      expect(wish(hand), CardFace.nine);
    });

    test('wishes nothing when no face binds anyone else', () {
      final played = [
        for (final card in cardIdentifiers.values)
          if (card.color != CardColor.special) card,
      ];
      expect(wish(mahJong, played: played), CardFace.none);
    });

    group('when players are out', () {
      final hand = [mahJong.first, Card(CardFace.two, CardColor.red)];
      final aceGreen = Card(CardFace.ace, CardColor.green);

      CardFace wishWith(
        Map<String, List<Card>> otherHands, {
        SchupfAction? passed,
      }) => strategy.selectWish(
        aiSnapshot(myHand: hand, otherHands: otherHands),
        aiTestSelfId,
        hand,
        aiEmptyDeck(),
        passed: passed,
      );

      test("does not wish an unknown ace that may be the partner's, "
          'as in the latest game', () {
        // One opponent is out; the last ace is with the partner (who
        // called Grand Tichu) and the wish forced it onto the Mah Jong.
        expect(
          wishWith({
            aiTestLeftId: const [],
            aiTestPartnerId: [aceGreen, Card(CardFace.eight, CardColor.red)],
            aiTestRightId: [Card(CardFace.seven, CardColor.blue)],
          }),
          CardFace.none,
        );
      });

      test('still wishes the card passed to the opponent left in', () {
        final passed = _passed(
          toLeft: Card(CardFace.three, CardColor.blue),
          toPartner: Card(CardFace.ace, CardColor.red),
          toRight: Card(CardFace.seven, CardColor.blue),
        );
        expect(
          wishWith({
            aiTestLeftId: const [],
            aiTestPartnerId: [aceGreen],
            aiTestRightId: [Card(CardFace.seven, CardColor.blue)],
          }, passed: passed),
          CardFace.seven,
        );
      });

      test('wishes the highest face when only opponents can hold it', () {
        expect(
          wishWith({
            aiTestLeftId: [aceGreen],
            aiTestPartnerId: const [],
            aiTestRightId: [Card(CardFace.seven, CardColor.blue)],
          }),
          CardFace.ace,
        );
      });

      test('wishes nothing once both opponents are out', () {
        expect(
          wishWith({
            aiTestLeftId: const [],
            aiTestPartnerId: [aceGreen],
            aiTestRightId: const [],
          }),
          CardFace.none,
        );
      });
    });
  });
}
