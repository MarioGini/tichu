import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/turn/tichu_data.dart';

import '../../utils/test_table.dart';

void main() {
  testWidgets('enables bomb button when hand contains bomb', (tester) async {
    final bombHand = [
      Card(CardFace.five, CardColor.red),
      Card(CardFace.five, CardColor.blue),
      Card(CardFace.five, CardColor.green),
      Card(CardFace.five, CardColor.black),
      Card(CardFace.two, CardColor.red),
    ];

    // The left opponent's turn, on a trick from the right opponent.
    await TestTable.start(
      tester,
      TablePosition(
        hands: [
          bombHand,
          [Card(CardFace.seven, CardColor.black)],
          [Card(CardFace.eight, CardColor.black)],
          [Card(CardFace.nine, CardColor.black)],
        ],
        trick: [Card(CardFace.three, CardColor.green)],
        toMove: 1,
      ),
      opponentDelaySeconds: 5,
    );

    final bombButtonFinder = find.widgetWithText(OutlinedButton, 'Bomb');
    expect(bombButtonFinder, findsOneWidget);

    final bombButton = tester.widget<OutlinedButton>(bombButtonFinder);
    expect(bombButton.onPressed, isNotNull);
  });
}
