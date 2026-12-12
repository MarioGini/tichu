import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/screens/game/game_screen.dart';
import 'package:tichu/widgets/card_widget.dart';
import 'package:tichu/widgets/trick_display.dart';

import '../../utils/test_game_fixtures.dart';
import '../../utils/test_game_match_service.dart';

final _dog = Card(CardFace.dog, CardColor.special);

Future<FakeGameMatchService> _start(WidgetTester tester) async {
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
  return backend;
}

Finder _trickCard(CardFace face) => find.descendant(
  of: find.byType(TrickDisplay),
  matching: find.byWidgetPredicate(
    (widget) => widget is CardWidget && widget.card.face == face,
  ),
);

void main() {
  testWidgets('the Dog stays on the table until the next lead', (tester) async {
    final backend = await _start(tester);
    // The engine clears the trick at once and hands the lead on.
    backend.emit(
      buildPlayerSnapshot(
        currentPlayerId: testOpponentPartnerId,
        lastPlayedTurn: TichuTurn(TurnType.dog, [_dog]),
        playedCards: [_dog],
      ),
      revision: 2,
    );
    await tester.pump();
    expect(_trickCard(CardFace.dog), findsOneWidget);
    expect(find.text('Dog: lead to Opponent 2 (Partner)'), findsOneWidget);

    final lead = TichuTurn(TurnType.single, [
      Card(CardFace.nine, CardColor.red),
    ]);
    backend.emit(
      buildPlayerSnapshot(
        currentPlayerId: testOpponentRightId,
        deck: DeckState(lead, CardFace.none),
        lastPlayedBy: testOpponentPartnerId,
        lastPlayedTurn: lead,
        playedCards: [_dog, ...lead.cards],
      ),
      revision: 3,
    );
    await tester.pump();
    expect(_trickCard(CardFace.dog), findsNothing);
    expect(_trickCard(CardFace.nine), findsOneWidget);
  });
}
