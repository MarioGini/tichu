import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/card_identifiers.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/screens/game/widgets/last_hand_view.dart';
import 'package:tichu/widgets/card_widget.dart';

import '../../../utils/test_game_fixtures.dart';

void main() {
  Future<void> show(WidgetTester tester, int seat, List<Card> cards) =>
      tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                child: LastHandView(
                  lastHand: (player: testPlayers[seat], cards: cards),
                  localTeam: 0,
                ),
              ),
            ),
          ),
        ),
      );

  testWidgets('shows the cards and their points for our team', (tester) async {
    await show(tester, 1, [
      Card(CardFace.king, CardColor.red),
      Card(CardFace.five, CardColor.blue),
    ]);
    expect(find.text('Left in hand: Opponent 1'), findsOne);
    expect(find.byType(CardWidget), findsNWidgets(2));
    expect(find.text('15 points to your team'), findsOne);
  });

  testWidgets('a Phoenix left by our team costs the others', (tester) async {
    await show(tester, 2, [Card(CardFace.phoenix, CardColor.special)]);
    expect(find.text('−25 points to the other team'), findsOne);
  });

  testWidgets('a full hand fits a phone', (tester) async {
    await show(tester, 3, cardIdentifiers.values.take(14).toList());
    expect(tester.takeException(), isNull);
    expect(find.byType(CardWidget), findsNWidgets(14));
  });
}
