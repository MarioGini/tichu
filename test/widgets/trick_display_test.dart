import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/widgets/card_widget.dart';
import 'package:tichu/widgets/trick_display.dart';

void main() {
  Widget buildWidget(TrickDisplay child) => MaterialApp(
    home: Scaffold(body: Center(child: child)),
  );

  testWidgets('does not render wish row when no active wish exists', (
    tester,
  ) async {
    await tester.pumpWidget(
      buildWidget(
        const TrickDisplay(
          cards: [],
          currentWinnerLabel: '',
          activeWish: CardFace.none,
        ),
      ),
    );

    expect(find.text('Wish:'), findsNothing);
    expect(find.byType(CardValueChip), findsNothing);
  });

  testWidgets('renders wish row when active wish exists', (tester) async {
    await tester.pumpWidget(
      buildWidget(
        const TrickDisplay(
          cards: [],
          currentWinnerLabel: '',
          activeWish: CardFace.ace,
        ),
      ),
    );

    expect(find.byType(CardValueChip), findsOneWidget);
    expect(find.text('A'), findsOneWidget);
  });

  testWidgets('does not duplicate wish card when trick already has Mahjong', (
    tester,
  ) async {
    await tester.pumpWidget(
      buildWidget(
        TrickDisplay(
          cards: [Card(CardFace.mahJong, CardColor.special)],
          currentWinnerLabel: '',
          activeWish: CardFace.nine,
        ),
      ),
    );

    expect(find.byType(CardWidget), findsOneWidget);
    expect(find.byType(CardValueChip), findsOneWidget);
    expect(find.text('9'), findsOneWidget);
  });

  testWidgets('a lone Phoenix half covers the single it was played on', (
    tester,
  ) async {
    final king = Card(CardFace.king, CardColor.blue);
    await tester.pumpWidget(
      buildWidget(
        TrickDisplay(
          cards: const [Card.phoenix(13.5)],
          cardUnderPhoenix: king,
          currentWinnerLabel: 'Played by Joana',
          activeWish: CardFace.none,
        ),
      ),
    );

    final cards = find.byType(CardWidget);
    expect(cards, findsNWidgets(2));
    // The later one is drawn on top.
    expect(tester.widget<CardWidget>(cards.first).card, king);
    final under = tester.getRect(cards.first);
    final phoenix = tester.getRect(cards.last);
    expect(phoenix.left, greaterThan(under.left));
    expect(phoenix.left, lessThan(under.center.dx));
  });

  testWidgets('a 14-card straight fits the trick box width', (tester) async {
    final straight = [
      Card(CardFace.mahJong, CardColor.special),
      for (final face in CardFace.values.where(
        (f) => f.index >= CardFace.two.index && f.index <= CardFace.ace.index,
      ))
        Card(face, CardColor.red),
    ];
    expect(straight, hasLength(14));
    // A short, narrow trick box (phone portrait).
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 260,
              height: 200,
              child: TrickDisplay(
                cards: straight,
                currentWinnerLabel: 'You',
                activeWish: CardFace.none,
              ),
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    final box = tester.getRect(find.byType(TrickDisplay));
    final cards = find.byType(CardWidget);
    expect(cards, findsNWidgets(14));
    for (var i = 0; i < 14; i++) {
      final rect = tester.getRect(cards.at(i));
      expect(rect.left, greaterThanOrEqualTo(box.left), reason: 'card $i');
      expect(rect.right, lessThanOrEqualTo(box.right), reason: 'card $i');
    }
  });
}
