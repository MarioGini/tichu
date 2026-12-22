import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tichu/screens/game/widgets/penguin_firework.dart';
import 'package:tichu/screens/game/widgets/tichu_out_overlay.dart';

void main() {
  test('each celebration is grander than the one before', () {
    const order = Celebration.values;
    for (var i = 1; i < order.length; i++) {
      expect(order[i].seconds, greaterThan(order[i - 1].seconds));
      expect(order[i].rockets, greaterThanOrEqualTo(order[i - 1].rockets));
      expect(
        order[i].penguins.length,
        greaterThanOrEqualTo(order[i - 1].penguins.length),
      );
    }
    expect(order.last.penguins.last.penguin, Penguin.emperor);
    final others = order.expand((c) => c.penguins).map((b) => b.penguin);
    expect(others.where((p) => p == Penguin.emperor), hasLength(1));
  });

  test('each celebration has its own colour, the last one gold', () {
    final mains = Celebration.values.map((c) => c.colors.main).toSet();
    expect(mains, hasLength(Celebration.values.length));
    expect(Celebration.grandTichuMatch.colors, FireworkColors.gold);
  });

  test('every penguin show is over before its celebration ends', () {
    for (final celebration in Celebration.values) {
      for (final burst in celebration.penguins) {
        expect(
          burst.at + PenguinBurst.life,
          lessThanOrEqualTo(celebration.seconds),
          reason: '${celebration.name} ${burst.penguin.name}',
        );
      }
    }
  });

  for (final celebration in Celebration.values) {
    testWidgets('${celebration.name} plays to its end', (tester) async {
      var done = false;
      await tester.pumpWidget(
        MaterialApp(
          home: TichuOutOverlay(
            celebration: celebration,
            isPositive: true,
            onDone: () => done = true,
          ),
        ),
      );
      const frame = Duration(milliseconds: 100);
      for (var t = Duration.zero; t <= celebration.duration; t += frame) {
        await tester.pump(frame);
      }
      expect(find.text('${celebration.label}!'), findsWidgets);
      expect(done, isTrue);
    });
  }

  testWidgets('a running show turns into a grander one', (tester) async {
    Future<void> show(Celebration celebration) => tester.pumpWidget(
      MaterialApp(
        home: TichuOutOverlay(
          celebration: celebration,
          isPositive: true,
          onDone: () {},
        ),
      ),
    );
    await show(Celebration.tichu);
    // Into the penguin's burst.
    await tester.pump(const Duration(milliseconds: 1500));
    await show(Celebration.tichuMatch);
    await tester.pump(const Duration(milliseconds: 1500));
    expect(find.text('TICHU MATCH!'), findsWidgets);
    expect(find.text('TICHU!'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });
}
