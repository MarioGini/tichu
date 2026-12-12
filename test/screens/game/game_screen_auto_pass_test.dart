import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/auto_pass.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import '../../utils/test_table.dart';

final _straight = TichuTurn(TurnType.straight, [
  for (final face in [
    CardFace.two,
    CardFace.three,
    CardFace.four,
    CardFace.five,
    CardFace.six,
  ])
    Card(face, CardColor.red),
]);

/// The person to answer [trick], played by their right opponent. Bot moves
/// show slowly, so the turn does not come back within a test.
Future<TestTable> _start(
  WidgetTester tester, {
  required List<Card> hand,
  required TichuTurn trick,
  AutoPassMode mode = AutoPassMode.on,
}) => TestTable.start(
  tester,
  TablePosition(
    hands: [
      hand,
      [Card(CardFace.seven, CardColor.black)],
      [Card(CardFace.eight, CardColor.black)],
      [Card(CardFace.nine, CardColor.black)],
    ],
    trick: trick.cards,
  ),
  opponentDelaySeconds: 5,
  autoPassMode: mode,
);

void main() {
  testWidgets(
    'autopass is on by default: passes when no card beats the trick',
    (tester) async {
      final backend = await _start(
        tester,
        hand: [Card(CardFace.two, CardColor.green)],
        trick: TichuTurn(TurnType.single, [Card(CardFace.ace, CardColor.red)]),
      );

      await tester.pump(Duration.zero);
      expect(backend.actions.whereType<PassAction>(), hasLength(1));
    },
  );

  testWidgets('passes right away when holding too few cards', (tester) async {
    final backend = await _start(
      tester,
      hand: [
        Card(CardFace.two, CardColor.green),
        Card(CardFace.three, CardColor.green),
      ],
      trick: _straight,
    );

    await tester.pump(Duration.zero);
    expect(backend.actions.whereType<PassAction>(), hasLength(1));
  });

  testWidgets('limited passes after a delay like a pass by hand', (
    tester,
  ) async {
    final backend = await _start(
      tester,
      hand: [
        Card(CardFace.two, CardColor.green),
        Card(CardFace.three, CardColor.green),
      ],
      trick: _straight,
      mode: AutoPassMode.limited,
    );

    await tester.pump(const Duration(milliseconds: 700));
    expect(backend.actions.whereType<PassAction>(), isEmpty);

    await tester.pump(const Duration(milliseconds: 800));
    expect(backend.actions.whereType<PassAction>(), hasLength(1));
  });

  testWidgets('does not pass when a card beats the trick', (tester) async {
    final backend = await _start(
      tester,
      hand: [Card(CardFace.ace, CardColor.green)],
      trick: TichuTurn(TurnType.single, [Card(CardFace.two, CardColor.red)]),
    );

    await tester.pump(const Duration(seconds: 2));
    expect(backend.actions.whereType<PassAction>(), isEmpty);
  });

  testWidgets('a pass by hand is not followed by another', (tester) async {
    final backend = await _start(
      tester,
      hand: [
        Card(CardFace.two, CardColor.green),
        Card(CardFace.three, CardColor.green),
      ],
      trick: _straight,
    );

    await tester.tap(find.widgetWithText(ElevatedButton, 'Pass'));
    await tester.pump(const Duration(seconds: 2));
    expect(backend.actions.whereType<PassAction>(), hasLength(1));
  });

  testWidgets('an auto-pass shows an "Auto-passed" badge for a moment', (
    tester,
  ) async {
    await _start(
      tester,
      hand: [Card(CardFace.two, CardColor.green)],
      trick: TichuTurn(TurnType.single, [Card(CardFace.ace, CardColor.red)]),
    );

    await tester.pump(Duration.zero);
    await tester.pump(const Duration(milliseconds: 300));
    final badge = find.text('Auto-passed');
    expect(badge, findsOneWidget);
    double opacity() => tester
        .widget<AnimatedOpacity>(
          find.ancestor(of: badge, matching: find.byType(AnimatedOpacity)),
        )
        .opacity;
    expect(opacity(), 1);

    await tester.pump(autoPassBadgeDuration);
    expect(opacity(), 0);
  });

  testWidgets('a pass by hand shows no badge', (tester) async {
    await _start(
      tester,
      hand: [
        Card(CardFace.two, CardColor.green),
        Card(CardFace.three, CardColor.green),
      ],
      trick: _straight,
      mode: AutoPassMode.limited,
    );

    await tester.tap(find.widgetWithText(ElevatedButton, 'Pass'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Auto-passed'), findsOneWidget);
    expect(
      tester
          .widget<AnimatedOpacity>(
            find.ancestor(
              of: find.text('Auto-passed'),
              matching: find.byType(AnimatedOpacity),
            ),
          )
          .opacity,
      0,
    );
  });
}
