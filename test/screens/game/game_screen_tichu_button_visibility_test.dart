import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import '../../utils/test_table.dart';

void main() {
  testWidgets('shows and enables Tichu while eligible even off-turn', (
    tester,
  ) async {
    // The left opponent leads; the person has not played a card yet.
    final backend = await TestTable.start(
      tester,
      TablePosition(
        hands: [
          [
            Card(CardFace.two, CardColor.red),
            Card(CardFace.three, CardColor.blue),
          ],
          [Card(CardFace.seven, CardColor.black)],
          [Card(CardFace.eight, CardColor.black)],
          [Card(CardFace.nine, CardColor.black)],
        ],
        toMove: 1,
      ),
      opponentDelaySeconds: 5,
    );

    final tichuButtonFinder = find.widgetWithText(OutlinedButton, 'Tichu');
    expect(tichuButtonFinder, findsOneWidget);

    final tichuButton = tester.widget<OutlinedButton>(tichuButtonFinder);
    expect(tichuButton.onPressed, isNotNull);

    await tester.tap(tichuButtonFinder);
    await tester.pump();

    expect(backend.actions.whereType<CallTichuAction>(), hasLength(1));
  });
}
