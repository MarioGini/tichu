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
                icon: Icons.psychology_alt,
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
}
