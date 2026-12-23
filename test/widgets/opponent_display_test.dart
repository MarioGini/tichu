import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/widgets/opponent_display.dart';
import 'package:tichu/widgets/player_state_frame.dart';

void main() {
  testWidgets('player box is always square', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 300,
              height: 180,
              child: OpponentDisplay(
                name: 'Opponent Top',
                cardCount: 8,
                isActive: false,
                isFinished: false,
                tichuDeclared: false,
                grandTichuDeclared: false,
                finishPosition: null,
                isBot: true,
                isOurTeam: false,
                teamScore: 0,
              ),
            ),
          ),
        ),
      ),
    );

    final boxSize = tester.getSize(
      find
          .descendant(
            of: find.byType(OpponentDisplay),
            matching: find.byType(AnimatedContainer),
          )
          .first,
    );

    expect(boxSize.width, closeTo(boxSize.height, 0.001));
  });

  Widget seat({
    required String name,
    required bool isBot,
    int? finishPosition,
  }) => MaterialApp(
    home: Scaffold(
      body: SizedBox(
        width: 200,
        height: 200,
        child: OpponentDisplay(
          name: name,
          cardCount: 8,
          isActive: false,
          isFinished: false,
          tichuDeclared: false,
          grandTichuDeclared: false,
          finishPosition: finishPosition,
          isBot: isBot,
          isOurTeam: true,
          teamScore: 0,
        ),
      ),
    ),
  );

  testWidgets('a call outlines the seat, tile or pill', (tester) async {
    for (final pill in [false, true]) {
      for (final (grand, color) in [
        (false, tichuCallColor(isGrand: false)),
        (true, tichuCallColor(isGrand: true)),
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            home: OpponentDisplay(
              name: 'Alice',
              cardCount: 8,
              isActive: true,
              isFinished: false,
              tichuDeclared: true,
              grandTichuDeclared: grand,
              finishPosition: null,
              isBot: true,
              isOurTeam: true,
              teamScore: 0,
              pill: pill,
            ),
          ),
        );
        final outline = tester.widget<DecoratedBox>(
          find
              .descendant(
                of: find.byType(TichuCallOutline),
                matching: find.byType(DecoratedBox),
              )
              .first,
        );
        final border = (outline.decoration as BoxDecoration).border! as Border;
        expect(border.top.color, color);
      }
    }
  });

  testWidgets('every bot shows the same robot avatar', (tester) async {
    for (final name in ['Alice', 'Bob']) {
      await tester.pumpWidget(seat(name: name, isBot: true));
      expect(find.byIcon(Icons.smart_toy), findsOneWidget);
      expect(find.text(name.substring(0, 1)), findsNothing);
    }
  });

  testWidgets('a person shows their initial, not the robot', (tester) async {
    await tester.pumpWidget(seat(name: 'mario', isBot: false));
    expect(find.text('M'), findsOneWidget);
    expect(find.byIcon(Icons.smart_toy), findsNothing);
  });

  testWidgets('cards left show on a card chip, a place on a medal', (
    tester,
  ) async {
    await tester.pumpWidget(seat(name: 'Alice', isBot: true));
    expect(find.byKey(const ValueKey('card-count')), findsOneWidget);
    expect(find.byKey(const ValueKey('finish-medal')), findsNothing);

    await tester.pumpWidget(
      seat(name: 'Alice', isBot: true, finishPosition: 1),
    );
    expect(find.byKey(const ValueKey('card-count')), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('finish-medal')),
        matching: find.text('1'),
      ),
      findsOneWidget,
    );
  });
}
