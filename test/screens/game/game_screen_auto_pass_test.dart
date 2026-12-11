import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import '../../utils/test_table.dart';

Card _c(CardFace face, CardColor color) => Card(face, color);

final List<Card> _straight = [
  for (final face in [
    CardFace.two,
    CardFace.three,
    CardFace.four,
    CardFace.five,
    CardFace.six,
  ])
    _c(face, CardColor.red),
];

/// The person at seat 0 to answer [trick], played by their right opponent.
TablePosition _answering(List<Card> hand, List<Card> trick) => TablePosition(
  hands: [
    hand,
    [_c(CardFace.seven, CardColor.black)],
    [_c(CardFace.eight, CardColor.black)],
    [_c(CardFace.nine, CardColor.black)],
  ],
  trick: trick,
  trickBySeat: 3,
);

void main() {
  testWidgets(
    'autopass is on by default: passes when no card beats the trick',
    (tester) async {
      final table = await TestTable.start(
        tester,
        position: _answering(
          [_c(CardFace.two, CardColor.green)],
          [_c(CardFace.ace, CardColor.red)],
        ),
      );

      await tester.pump(const Duration(milliseconds: 700));
      expect(table.actions.whereType<PassAction>(), isEmpty);

      await tester.pump(const Duration(milliseconds: 800));
      expect(table.actions.first, isA<PassAction>());
      await table.close(tester);
    },
  );

  testWidgets('passes after the delay when holding too few cards', (
    tester,
  ) async {
    final table = await TestTable.start(
      tester,
      position: _answering([
        _c(CardFace.two, CardColor.green),
        _c(CardFace.three, CardColor.green),
      ], _straight),
    );

    await tester.pump(const Duration(milliseconds: 700));
    expect(table.actions.whereType<PassAction>(), isEmpty);

    await tester.pump(const Duration(milliseconds: 800));
    expect(table.actions.first, isA<PassAction>());
    await table.close(tester);
  });

  testWidgets('does not pass when a card beats the trick', (tester) async {
    final table = await TestTable.start(
      tester,
      position: _answering(
        [_c(CardFace.ace, CardColor.green)],
        [_c(CardFace.two, CardColor.red)],
      ),
    );

    await tester.pump(const Duration(seconds: 2));
    expect(table.actions, isEmpty);
    await table.close(tester);
  });

  testWidgets('a pass by hand during the delay is not followed by another', (
    tester,
  ) async {
    final table = await TestTable.start(
      tester,
      position: _answering([
        _c(CardFace.two, CardColor.green),
        _c(CardFace.three, CardColor.green),
      ], _straight),
      // The bots' moves show slowly: the turn does not come back meanwhile.
      opponentDelaySeconds: 5,
    );

    await tester.tap(find.widgetWithText(ElevatedButton, 'Pass'));
    await tester.pump(const Duration(seconds: 2));
    expect(table.actions.whereType<PassAction>(), hasLength(1));
    await table.close(tester);
  });

  testWidgets('passes when the turn comes back before the own move returns', (
    tester,
  ) async {
    // A local game answers a move only once the bots have moved, and bots
    // take time to think: the turn comes back while the person's last
    // confirmation is still on its way. The left opponent tops the Ace with
    // the Phoenix, and the 3 cannot beat it.
    final table = await TestTable.start(
      tester,
      position: TablePosition(
        hands: [
          [
            _c(CardFace.ace, CardColor.green),
            _c(CardFace.three, CardColor.green),
          ],
          [
            _c(CardFace.phoenix, CardColor.special),
            _c(CardFace.four, CardColor.red),
          ],
          [_c(CardFace.five, CardColor.red)],
          [_c(CardFace.six, CardColor.red)],
        ],
        trick: [_c(CardFace.two, CardColor.red)],
        trickBySeat: 3,
      ),
      botThinkTime: const Duration(milliseconds: 100),
      botScripts: {
        1: [
          BotMove.play([_c(CardFace.phoenix, CardColor.special)]),
        ],
      },
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(seconds: 2));

    final moves = table.actions
        .where((a) => a is PlayTurnAction || a is PassAction)
        .toList();
    expect(moves.first, isA<PlayTurnAction>());
    expect(moves[1], isA<PassAction>());
    await table.close(tester);
  });
}
