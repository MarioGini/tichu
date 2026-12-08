import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tichu/screens/game/widgets/penguin_firework.dart';
import 'package:tichu/screens/game/widgets/tichu_celebration_overlay.dart';

void main() {
  Widget overlay({required bool firework}) => MaterialApp(
    home: TichuCelebrationOverlay(
      message: 'A and B went out first and second!',
      label: 'MATCH',
      icon: Icons.celebration,
      showPenguinFirework: firework,
    ),
  );

  testWidgets('match celebration fires the penguin firework, which ends', (
    tester,
  ) async {
    await tester.pumpWidget(overlay(firework: true));
    expect(find.byType(PenguinFirework), findsOneWidget);
    expect(find.text('MATCH'), findsOneWidget);
    expect(find.byIcon(Icons.celebration), findsOneWidget);
    // The firework plays a fixed number of cycles, then stops.
    await tester.pumpAndSettle();
  });

  testWidgets('Tichu celebration has no firework', (tester) async {
    await tester.pumpWidget(overlay(firework: false));
    expect(find.byType(PenguinFirework), findsNothing);
  });
}
