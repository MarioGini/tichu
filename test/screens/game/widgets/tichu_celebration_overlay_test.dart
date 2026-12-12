import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tichu/screens/game/widgets/tichu_celebration_overlay.dart';
import 'package:tichu/screens/game/widgets/trick_event_overlay.dart';

void main() {
  testWidgets('game result slams in its badge', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: TichuCelebrationOverlay(
          message: 'Your team wins the game!',
          label: 'GAME',
        ),
      ),
    );
    expect(find.byType(EventSlamOverlay), findsOneWidget);
    expect(find.text('Your team wins the game!'), findsOneWidget);
  });
}
