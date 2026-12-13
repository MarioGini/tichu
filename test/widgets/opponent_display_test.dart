import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/widgets/opponent_display.dart';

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

  Widget seat({required String name, required bool isBot}) => MaterialApp(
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
          finishPosition: null,
          isBot: isBot,
          isOurTeam: true,
          teamScore: 0,
        ),
      ),
    ),
  );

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
}
