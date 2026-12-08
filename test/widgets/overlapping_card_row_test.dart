import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/widgets/card_widget.dart';
import 'package:tichu/widgets/overlapping_card_row.dart';

void main() {
  testWidgets('single card scales down in narrow width without overflow', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 44,
            height: 80,
            child: OverlappingCardRow(
              itemCount: 1,
              cardWidth: CardWidget.compactWidth,
              cardHeight: CardWidget.compactHeight,
              height: 70,
              itemBuilder: (context, index) => CardWidget(
                card: Card(CardFace.ace, CardColor.blue),
                isSelected: false,
                compact: true,
              ),
            ),
          ),
        ),
      ),
    );

    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('rows that cannot keep minVisible shrink to fit the width', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 120,
              height: 100,
              child: OverlappingCardRow(
                itemCount: 10,
                cardWidth: 56,
                cardHeight: 80,
                minVisible: 20,
                itemBuilder: (context, index) =>
                    SizedBox(key: ValueKey(index), width: 56, height: 80),
              ),
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    for (var i = 0; i < 10; i++) {
      final rect = tester.getRect(find.byKey(ValueKey(i)));
      expect(rect.right, lessThanOrEqualTo(120), reason: 'card $i');
    }
  });
}
