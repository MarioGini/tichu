import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/auto_pass.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/screens/game/widgets/player_hand_area.dart';
import 'package:tichu/services/diagnostics/client_log.dart';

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

/// Keeps what the screen logs.
class _RecordingClientLog implements ClientLog {
  final List<Map<String, Object?>> entries = [];

  @override
  void add(
    String kind, {
    required String matchId,
    required String playerId,
    required Map<String, Object?> data,
  }) => entries.add({'kind': kind, ...data});
}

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

  testWidgets('the hand keeps its turn highlight briefly after an auto-pass', (
    tester,
  ) async {
    final backend = await _start(
      tester,
      hand: [Card(CardFace.two, CardColor.green)],
      trick: TichuTurn(TurnType.single, [Card(CardFace.ace, CardColor.red)]),
    );
    bool handActive() =>
        tester.widget<PlayerHandArea>(find.byType(PlayerHandArea)).isActive;

    await tester.pump(Duration.zero);
    await tester.pump();
    expect(backend.actions.whereType<PassAction>(), hasLength(1));
    expect(handActive(), isTrue);

    await tester.pump(autoPassHighlightDuration);
    expect(handActive(), isFalse);
  });

  testWidgets('a pass by hand ends the highlight at once', (tester) async {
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
    await tester.pump();
    await tester.pump();
    expect(
      tester.widget<PlayerHandArea>(find.byType(PlayerHandArea)).isActive,
      isFalse,
    );
  });

  testWidgets(
    "a guest passes when confirming the bot's move gives them the turn",
    (tester) async {
      // The right opponent leads an ace; the person confirms it after the
      // opponent delay, and that confirmation's answer comes after the view
      // in which it is their turn.
      final backend = await TestTable.start(
        tester,
        TablePosition(
          hands: [
            [Card(CardFace.two, CardColor.green)],
            [Card(CardFace.seven, CardColor.black)],
            [Card(CardFace.eight, CardColor.black)],
            [
              Card(CardFace.ace, CardColor.red),
              Card(CardFace.nine, CardColor.black),
            ],
          ],
          toMove: 3,
        ),
        scripts: {
          3: [
            [Card(CardFace.ace, CardColor.red)],
          ],
        },
        opponentDelaySeconds: 1,
        replyDelay: const Duration(milliseconds: 200),
      );

      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(backend.actions.whereType<PassAction>(), hasLength(1));
    },
  );

  testWidgets('logs why it passes or not', (tester) async {
    final log = _RecordingClientLog();
    await TestTable.start(
      tester,
      TablePosition(
        hands: [
          [Card(CardFace.two, CardColor.green)],
          [Card(CardFace.seven, CardColor.black)],
          [Card(CardFace.eight, CardColor.black)],
          [Card(CardFace.nine, CardColor.black)],
        ],
        trick: [Card(CardFace.ace, CardColor.red)],
      ),
      opponentDelaySeconds: 5,
      clientLog: log,
    );
    await tester.pump(Duration.zero);

    final autoPass = log.entries.where((e) => e['kind'] == 'auto-pass');
    expect(autoPass.first, containsPair('event', 'check'));
    expect(autoPass.first, containsPair('pass', true));
    expect(autoPass.first, containsPair('canPlayAny', false));
    expect(autoPass.first, containsPair('mode', 'on'));
    expect(autoPass.map((e) => e['event']), contains('fire'));
  });

  testWidgets('logs the opened match with its seat', (tester) async {
    final log = _RecordingClientLog();
    await TestTable.start(
      tester,
      TablePosition(
        hands: [
          [Card(CardFace.king, CardColor.green)],
          [Card(CardFace.seven, CardColor.black)],
          [Card(CardFace.eight, CardColor.black)],
          [Card(CardFace.nine, CardColor.black)],
        ],
      ),
      opponentDelaySeconds: 5,
      clientLog: log,
    );

    expect(log.entries.first, {'kind': 'match-open', 'seat': 0});
  });

  testWidgets('logs the playable cards when it does not pass', (tester) async {
    final log = _RecordingClientLog();
    await TestTable.start(
      tester,
      TablePosition(
        hands: [
          [Card(CardFace.king, CardColor.green)],
          [Card(CardFace.seven, CardColor.black)],
          [Card(CardFace.eight, CardColor.black)],
          [Card(CardFace.nine, CardColor.black)],
        ],
        trick: [Card(CardFace.ten, CardColor.red)],
      ),
      opponentDelaySeconds: 5,
      clientLog: log,
    );
    await tester.pump(Duration.zero);

    final entry = log.entries.firstWhere((e) => e['kind'] == 'auto-pass');
    expect(entry, containsPair('pass', false));
    expect(entry['legal'], isNotEmpty);
  });
}
