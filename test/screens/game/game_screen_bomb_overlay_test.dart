import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/screens/game/game_screen.dart';
import 'package:tichu/screens/game/widgets/bomb_overlay.dart';

import '../../utils/test_game_fixtures.dart';
import '../../utils/test_game_match_service.dart';

final _bomb = TichuTurn(TurnType.bomb, [
  Card(CardFace.nine, CardColor.red),
  Card(CardFace.nine, CardColor.blue),
  Card(CardFace.nine, CardColor.green),
  Card(CardFace.nine, CardColor.black),
]);

Future<void> _play(
  WidgetTester tester, {
  required String playedBy,
  required TichuTurn turn,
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
  backend.emit(buildPlayerSnapshot());
  await tester.pump();
  backend.emit(
    buildPlayerSnapshot(
      lastPlayedBy: playedBy,
      lastPlayedTurn: turn,
      playedCards: turn.cards,
    ),
    revision: 2,
  );
  await tester.pump();
}

void main() {
  testWidgets('a bomb shows the bomb overlay until it has run', (
    tester,
  ) async {
    await _play(tester, playedBy: testOpponentLeftId, turn: _bomb);
    expect(find.byType(BombOverlay), findsOneWidget);
    expect(find.textContaining('played a bomb!'), findsOneWidget);

    const frame = Duration(milliseconds: 100);
    for (var t = Duration.zero; t <= BombOverlay.duration; t += frame) {
      await tester.pump(frame);
    }
    expect(find.byType(BombOverlay), findsNothing);
  });

  testWidgets('own bomb says so', (tester) async {
    await _play(tester, playedBy: testHumanId, turn: _bomb);
    expect(find.text('You played a bomb!'), findsOneWidget);
    await tester.pump(BombOverlay.duration);
  });

  testWidgets('any other play shows no bomb overlay', (tester) async {
    await _play(
      tester,
      playedBy: testOpponentLeftId,
      turn: TichuTurn(TurnType.single, [Card(CardFace.nine, CardColor.red)]),
    );
    expect(find.byType(BombOverlay), findsNothing);
  });
}
