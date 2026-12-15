import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/move_generator.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/turn_handler.dart';

void main() {
  DeckState lead() =>
      DeckState(TichuTurn(TurnType.empty, const []), CardFace.none);
  final flush = [
    Card(CardFace.six, CardColor.green),
    Card(CardFace.seven, CardColor.green),
    Card(CardFace.eight, CardColor.green),
    Card(CardFace.nine, CardColor.green),
    Card(CardFace.ten, CardColor.green),
  ];
  bool oneSuit(TichuTurn t) => t.cards.every((c) => c.color == CardColor.green);

  test('a straight in one suit is only a bomb', () {
    final turns = generateLegalTurns(lead(), List.of(flush));
    expect(
      turns.where((t) => t.type == TurnType.straight && t.cards.length == 5),
      isEmpty,
    );
    expect(turns.where((t) => t.type == TurnType.bomb), hasLength(1));
  });

  test('another suit of a rank makes the plain straight', () {
    final hand = [...flush, Card(CardFace.eight, CardColor.red)];
    final straights = generateLegalTurns(
      lead(),
      hand,
    ).where((t) => t.type == TurnType.straight).toList();
    expect(straights, isNotEmpty);
    expect(straights.where(oneSuit), isEmpty);
  });

  test('played by a person, it is a bomb', () {
    expect(getTurn(List.of(flush)).type, TurnType.bomb);
  });

  group('straight flush against straight flush', () {
    const faces = [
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
    TichuTurn run(int from, int length, CardColor color) => getTurn([
      for (final face in faces.sublist(from, from + length)) Card(face, color),
    ]);

    final tenToAce = run(8, 5, CardColor.green);
    final twoToSeven = run(0, 6, CardColor.blue);
    final threeToSeven = run(1, 5, CardColor.red);

    test('they are bombs', () {
      for (final turn in [tenToAce, twoToSeven, threeToSeven]) {
        expect(turn.type, TurnType.bomb);
      }
    });

    test('a longer one beats a shorter one, whatever the ranks', () {
      expect(validTurn(tenToAce, twoToSeven), isTrue);
      expect(validTurn(twoToSeven, tenToAce), isFalse);
    });

    test('of the same length the higher one wins', () {
      expect(validTurn(threeToSeven, tenToAce), isTrue);
      expect(validTurn(tenToAce, threeToSeven), isFalse);
    });

    test('any straight flush beats four of a kind', () {
      final aces = getTurn([
        for (final color in [
          CardColor.green,
          CardColor.blue,
          CardColor.black,
          CardColor.red,
        ])
          Card(CardFace.ace, color),
      ]);
      expect(validTurn(aces, threeToSeven), isTrue);
      expect(validTurn(threeToSeven, aces), isFalse);
    });

    test('the move generator offers the longer one on the shorter', () {
      final hand = [
        for (final face in faces.sublist(0, 6)) Card(face, CardColor.blue),
      ];
      final turns = generateLegalTurns(
        DeckState(tenToAce, CardFace.none),
        hand,
      );
      expect(
        turns.where((t) => t.type == TurnType.bomb && t.cards.length == 6),
        hasLength(1),
      );
    });
  });
}
