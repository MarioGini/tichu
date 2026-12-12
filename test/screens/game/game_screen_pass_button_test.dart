import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/turn/tichu_data.dart';

import '../../utils/test_table.dart';

void main() {
  testWidgets('disables pass button when active wish can be fulfilled', (
    tester,
  ) async {
    await TestTable.start(
      tester,
      TablePosition(
        hands: [
          [Card(CardFace.ace, CardColor.green)],
          [Card(CardFace.seven, CardColor.black)],
          [Card(CardFace.eight, CardColor.black)],
          [Card(CardFace.nine, CardColor.black)],
        ],
        trick: [Card(CardFace.king, CardColor.red)],
        wish: CardFace.ace,
      ),
    );

    final passButtonFinder = find.widgetWithText(OutlinedButton, 'Pass');
    expect(passButtonFinder, findsOneWidget);

    final passButton = tester.widget<OutlinedButton>(passButtonFinder);
    expect(passButton.onPressed, isNull);
  });
}
