import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/wish_strategy.dart';
import 'package:tichu/game/card_identifiers.dart';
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

void main() {
  const strategy = DefaultWishStrategy();

  group('DefaultWishStrategy', () {
    test('uses preferred face when wishable', () {
      final wish = strategy.selectWish(
        _snapshot(aiDefaultHand()),
        aiTestSelfId,
        aiDefaultHand(),
        aiEmptyDeck(),
        preferredFace: CardFace.seven,
      );

      expect(wish, CardFace.seven);
    });

    test('falls back to highest missing card from A,K,Q,J,10', () {
      final hand = [
        Card(CardFace.ace, CardColor.red),
        Card(CardFace.king, CardColor.blue),
      ];

      final wish = strategy.selectWish(
        _snapshot(hand),
        aiTestSelfId,
        hand,
        aiEmptyDeck(),
      );

      expect(wish, CardFace.queen);
    });

    test('returns none if all high targets already in hand', () {
      final hand = [
        Card(CardFace.ace, CardColor.red),
        Card(CardFace.king, CardColor.blue),
        Card(CardFace.queen, CardColor.green),
        Card(CardFace.jack, CardColor.black),
        Card(CardFace.ten, CardColor.red),
      ];

      final wish = strategy.selectWish(
        _snapshot(hand),
        aiTestSelfId,
        hand,
        aiEmptyDeck(),
      );

      expect(wish, CardFace.none);
    });

    test('accepts every numeric/face preferred wish', () {
      const wishableFaces = [
        CardFace.two,
        CardFace.three,
        CardFace.four,
        CardFace.five,
        CardFace.six,
        CardFace.seven,
        CardFace.eight,
        CardFace.nine,
        CardFace.ten,
        CardFace.jack,
        CardFace.queen,
        CardFace.king,
        CardFace.ace,
      ];

      for (final face in wishableFaces) {
        final wish = strategy.selectWish(
          _snapshot(aiDefaultHand()),
          aiTestSelfId,
          aiDefaultHand(),
          aiEmptyDeck(),
          preferredFace: face,
        );
        expect(wish, face);
      }
    });

    test('ignores non-wishable preferred faces and falls back', () {
      const nonWishableFaces = [
        CardFace.none,
        CardFace.mahJong,
        CardFace.dragon,
        CardFace.phoenix,
        CardFace.dog,
      ];

      final hand = [Card(CardFace.king, CardColor.red)];

      for (final face in nonWishableFaces) {
        final wish = strategy.selectWish(
          _snapshot(hand),
          aiTestSelfId,
          hand,
          aiEmptyDeck(),
          preferredFace: face,
        );
        expect(wish, CardFace.ace);
      }
    });

    test('skips a preferred face whose cards are all played', () {
      // The latest game: the bot had passed a three to an opponent and
      // wished it after all four threes were played.
      final hand = [Card(CardFace.king, CardColor.red)];
      final wish = strategy.selectWish(
        _snapshot(hand, played: _allOf(CardFace.three)),
        aiTestSelfId,
        hand,
        aiEmptyDeck(),
        preferredFace: CardFace.three,
      );
      expect(wish, CardFace.ace);
    });

    test('skips a preferred face the others cannot hold', () {
      final hand = [Card(CardFace.three, CardColor.red)];
      final wish = strategy.selectWish(
        _snapshot(hand, played: _allOf(CardFace.three).sublist(0, 3)),
        aiTestSelfId,
        hand,
        aiEmptyDeck(),
        preferredFace: CardFace.three,
      );
      expect(wish, CardFace.ace);
    });

    test('falls back past high faces that are all played', () {
      final hand = [Card(CardFace.king, CardColor.red)];
      final wish = strategy.selectWish(
        _snapshot(hand, played: _allOf(CardFace.ace)),
        aiTestSelfId,
        hand,
        aiEmptyDeck(),
      );
      expect(wish, CardFace.queen);
    });
  });
}
