import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/widgets/card_widget.dart';

import '../../utils/test_table.dart';

void main() {
  testWidgets('shows dragon recipients as left then right from player view', (
    tester,
  ) async {
    // The person wins a trick with the Dragon: everyone passes on it.
    final backend = await TestTable.start(
      tester,
      TablePosition(
        hands: [
          [
            Card(CardFace.dragon, CardColor.special),
            Card(CardFace.two, CardColor.red),
          ],
          [Card(CardFace.seven, CardColor.black)],
          [Card(CardFace.eight, CardColor.black)],
          [Card(CardFace.nine, CardColor.black)],
        ],
      ),
    );
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is CardWidget && w.card.face == CardFace.dragon,
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    // The bots pass, and the dialog opens.
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('Who receives the dragon?'), findsOneWidget);

    final opponent3Button = find.widgetWithText(TextButton, 'Bot 3');
    final opponent1Button = find.widgetWithText(TextButton, 'Bot 1');
    expect(opponent3Button, findsOneWidget);
    expect(opponent1Button, findsOneWidget);

    final opponent3Dx = tester.getTopLeft(opponent3Button).dx;
    final opponent1Dx = tester.getTopLeft(opponent1Button).dx;
    expect(opponent3Dx, lessThan(opponent1Dx));

    await tester.tap(opponent3Button);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    final giveDragonActions = backend.actions.whereType<GiveDragonAction>();
    expect(giveDragonActions, hasLength(1));
    expect(giveDragonActions.single.targetPlayerId, backend.playerAt(3));
  });
  testWidgets('gives the dragon to the opponent who is out without asking', (
    tester,
  ) async {
    // Bot 1 goes out on the person's three; the person then wins the trick
    // with the Dragon.
    final backend = await TestTable.start(
      tester,
      TablePosition(
        hands: [
          [
            Card(CardFace.dragon, CardColor.special),
            Card(CardFace.two, CardColor.red),
          ],
          [Card(CardFace.seven, CardColor.black)],
          [Card(CardFace.eight, CardColor.black)],
          [Card(CardFace.nine, CardColor.black)],
        ],
        trick: [Card(CardFace.three, CardColor.green)],
        trickBySeat: 0,
        toMove: 1,
      ),
      scripts: {
        1: [
          [Card(CardFace.seven, CardColor.black)],
        ],
      },
    );
    // Bot 1 goes out, the others pass; the Dragon, the only card that
    // beats the seven, comes preselected.
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('Who receives the dragon?'), findsNothing);
    final giveDragonActions = backend.actions.whereType<GiveDragonAction>();
    expect(giveDragonActions, hasLength(1));
    expect(giveDragonActions.single.targetPlayerId, backend.playerAt(1));
  });
}
