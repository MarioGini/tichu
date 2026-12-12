import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/widgets/card_widget.dart';

void main() {
  Widget buildWidget(Card card) => MaterialApp(
    home: Scaffold(
      body: Center(child: CardWidget(card: card, isSelected: false)),
    ),
  );

  testWidgets('shows no value over a played phoenix', (tester) async {
    await tester.pumpWidget(buildWidget(const Card.phoenix(10.5)));

    expect(find.byType(CardValueChip), findsNothing);
    expect(find.text('10+'), findsNothing);
  });
}
