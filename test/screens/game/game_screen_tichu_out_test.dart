import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/screens/game/game_screen.dart';
import 'package:tichu/screens/game/widgets/tichu_out_overlay.dart';

import '../../utils/test_game_fixtures.dart';
import '../../utils/test_game_match_service.dart';

Future<FakeGameMatchService> _goOut(
  WidgetTester tester, {
  required String outId,
  required Map<String, TichuCall> calls,
}) async {
  final backend = FakeGameMatchService();
  await tester.pumpWidget(
    MaterialApp(
      home: GameScreen(
        matchService: backend,
        sessionHandle: backend.sessionHandle,
      ),
    ),
  );
  backend.emit(
    buildPlayerSnapshot(
      scoreState: ScoreState.initial().copyWith(tichuCalls: calls),
    ),
  );
  await tester.pump();
  backend.emit(
    buildPlayerSnapshot(
      scoreState: ScoreState.initial().copyWith(
        tichuCalls: calls,
        finishOrder: [outId],
      ),
    ),
    revision: 2,
  );
  await tester.pump();
  return backend;
}

/// Lets the overlay's animation run past [duration], frame by frame.
Future<void> _pumpFor(WidgetTester tester, Duration duration) async {
  const frame = Duration(milliseconds: 100);
  for (var t = Duration.zero; t <= duration + frame; t += frame) {
    await tester.pump(frame);
  }
}

void main() {
  testWidgets('partner going out on Tichu celebrates right away', (
    tester,
  ) async {
    await _goOut(
      tester,
      outId: testOpponentPartnerId,
      calls: {testOpponentPartnerId: TichuCall.tichu},
    );
    final overlay = tester.widget<TichuOutOverlay>(
      find.byType(TichuOutOverlay),
    );
    expect(overlay.isPositive, isTrue);
    expect(overlay.label, 'TICHU');

    await _pumpFor(tester, TichuOutOverlay.celebrationDuration);
    expect(find.byType(TichuOutOverlay), findsNothing);
  });

  testWidgets('opponent going out on Grand Tichu is a notification', (
    tester,
  ) async {
    await _goOut(
      tester,
      outId: testOpponentLeftId,
      calls: {testOpponentLeftId: TichuCall.grandTichu},
    );
    final overlay = tester.widget<TichuOutOverlay>(
      find.byType(TichuOutOverlay),
    );
    expect(overlay.isPositive, isFalse);
    expect(overlay.label, 'GRAND TICHU');
    expect(find.textContaining('against your team'), findsOneWidget);

    await _pumpFor(tester, TichuOutOverlay.notificationDuration);
    expect(find.byType(TichuOutOverlay), findsNothing);
  });

  testWidgets('going out without a call shows nothing', (tester) async {
    await _goOut(
      tester,
      outId: testOpponentLeftId,
      calls: {testOpponentPartnerId: TichuCall.tichu},
    );
    expect(find.byType(TichuOutOverlay), findsNothing);
  });
}
