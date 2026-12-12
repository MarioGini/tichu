import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tichu/screens/game/widgets/tichu_celebration_overlay.dart';

void main() {
  testWidgets('game result shows its message and no badge', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: TichuCelebrationOverlay(message: 'Your team wins the game!'),
      ),
    );
    expect(find.text('Your team wins the game!'), findsOneWidget);
    expect(find.text('GAME'), findsNothing);
    expect(find.text('Next'), findsOneWidget);
  });
}
