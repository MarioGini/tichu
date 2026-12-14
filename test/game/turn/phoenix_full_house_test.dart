import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/game_play_controller.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/move_generator.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/turn_handler.dart';
import 'package:tichu/game/turn/utils/full_house_utils.dart';
import 'package:tichu/screens/game/widgets/phoenix_full_house_dialog.dart';

import '../../utils/test_game_fixtures.dart';

void main() {
  final k1 = Card(CardFace.king, CardColor.black);
  final k2 = Card(CardFace.king, CardColor.red);
  final f1 = Card(CardFace.five, CardColor.black);
  final f2 = Card(CardFace.five, CardColor.red);
  final phoenix = Card(CardFace.phoenix, CardColor.special);
  final king = Card.getValue(CardFace.king);
  final five = Card.getValue(CardFace.five);

  TichuTurn fullHouse(CardFace triple, CardFace pair) =>
      TichuTurn(TurnType.fullHouse, [
        for (final color in [CardColor.black, CardColor.red, CardColor.blue])
          Card(triple, color),
        Card(pair, CardColor.black),
        Card(pair, CardColor.red),
      ]);

  group('getTurn', () {
    test('an unassigned Phoenix joins the higher pair', () {
      final turn = getTurn([k1, k2, f1, f2, phoenix]);
      expect(turn.type, TurnType.fullHouse);
      expect(turn.value, king);
    });

    test('a Phoenix with a value keeps it', () {
      final low = getTurn([k1, k2, f1, f2, Card.phoenix(five)]);
      expect(low.type, TurnType.fullHouse);
      expect(low.value, five);
      final high = getTurn([k1, k2, f1, f2, Card.phoenix(king)]);
      expect(high.value, king);
    });

    test('the lower reading is checked against the table', () {
      final table = DeckState(
        fullHouse(CardFace.seven, CardFace.two),
        CardFace.none,
      );
      final handler = TurnHandler();
      expect(
        handler.handleTurn(table, [
          k1,
          k2,
          f1,
          f2,
          Card.phoenix(five),
        ], CardFace.none).turn,
        TichuTurn.invalid(),
      );
      expect(
        handler
            .handleTurn(table, [
              k1,
              k2,
              f1,
              f2,
              Card.phoenix(king),
            ], CardFace.none)
            .turn
            .value,
        king,
      );
    });
  });

  test('bots get only the higher reading of two pairs and the Phoenix', () {
    final nine1 = Card(CardFace.nine, CardColor.black);
    final nine2 = Card(CardFace.nine, CardColor.red);
    final turns = generateLegalTurns(
      DeckState(TichuTurn(TurnType.empty, const []), CardFace.none),
      [k1, k2, f1, f2, nine1, nine2, phoenix],
    ).where((t) => t.type == TurnType.fullHouse).toList();
    expect(turns.where(isLowerPhoenixReading), isEmpty);
    // K K K 5 5, K K K 9 9, 9 9 9 5 5: one per set of cards.
    expect(turns.map((t) => t.value).toList()..sort(), [
      Card.getValue(CardFace.nine),
      king,
      king,
    ]);
  });

  group('GamePlayController.fullHouseReadings', () {
    final controller = GamePlayController();
    final hand = [k1, k2, f1, f2, phoenix];

    List<TichuTurn> readings(TichuTurn trick) => controller.fullHouseReadings(
      snapshot: buildPlayerSnapshot(
        currentPlayerId: testHumanId,
        hand: hand,
        deck: DeckState(trick, CardFace.none),
      ),
      selectedCards: hand,
      hand: hand,
    );

    test('both on an empty table, the higher first', () {
      final both = readings(TichuTurn(TurnType.empty, const []));
      expect(both.map((t) => t.value), [king, five]);
      expect(both.map(PhoenixFullHouseDialog.describe), [
        'K K K 5 5 (Phoenix as K)',
        '5 5 5 K K (Phoenix as 5)',
      ]);
    });

    test('only the higher one where the lower cannot beat the table', () {
      final one = readings(fullHouse(CardFace.seven, CardFace.two));
      expect(one.map((t) => t.value), [king]);
    });

    test('none for a full house without a choice', () {
      final k3 = Card(CardFace.king, CardColor.blue);
      final cards = [k1, k2, k3, f1, phoenix];
      expect(
        controller.fullHouseReadings(
          snapshot: buildPlayerSnapshot(
            currentPlayerId: testHumanId,
            hand: cards,
            deck: DeckState(TichuTurn(TurnType.empty, const []), CardFace.none),
          ),
          selectedCards: cards,
          hand: cards,
        ),
        isEmpty,
      );
    });
  });
}
