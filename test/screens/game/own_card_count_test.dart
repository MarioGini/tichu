import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/turn/tichu_data.dart';

import '../../utils/test_table.dart';

void main() {
  testWidgets('the hand header shows how many cards the person holds', (
    tester,
  ) async {
    await TestTable.start(
      tester,
      TablePosition(
        hands: [
          [
            Card(CardFace.two, CardColor.green),
            Card(CardFace.three, CardColor.green),
            Card(CardFace.four, CardColor.green),
          ],
          [Card(CardFace.seven, CardColor.black)],
          [Card(CardFace.eight, CardColor.black)],
          [Card(CardFace.nine, CardColor.black)],
        ],
      ),
    );

    expect(
      find.descendant(
        of: find.byKey(const ValueKey('own-card-count')),
        matching: find.text('3'),
      ),
      findsOneWidget,
    );
  });
}
