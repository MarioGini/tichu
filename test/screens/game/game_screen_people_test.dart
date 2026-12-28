import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/profile/game_options.dart';
import 'package:tichu/screens/game/game_screen.dart';
import 'package:tichu/widgets/card_widget.dart';
import 'package:tichu/widgets/pending_play_slot.dart';
import 'package:tichu/widgets/trick_display.dart';

import '../../utils/test_game_fixtures.dart';
import '../../utils/test_game_match_service.dart';

/// The table with a person (or, with [bot], a bot) on the left.
List<GamePlayer> _players({bool bot = false}) => [
  for (final player in testPlayers)
    if (player.id == testOpponentLeftId)
      GamePlayer(
        id: player.id,
        name: 'Joana',
        seat: player.seat,
        type: bot ? PlayerType.automated : PlayerType.human,
      )
    else
      player,
];

final TichuTurn _nine = getTurn([Card(CardFace.nine, CardColor.red)]);
final TichuTurn _ten = getTurn([Card(CardFace.ten, CardColor.red)]);

/// Joana holds [cards] cards and has just played [played], if any.
PlayerSnapshot _table({required int cards, TichuTurn? played}) =>
    buildPlayerSnapshot(
      players: _players(),
      currentPlayerId: played == null ? testOpponentLeftId : testHumanId,
      opponentCardCounts: {
        testOpponentLeftId: cards,
        testOpponentPartnerId: 14,
        testOpponentRightId: 14,
      },
      deck: played == null ? null : DeckState(played, CardFace.none),
      lastPlayedBy: played == null ? null : testOpponentLeftId,
      lastPlayedTurn: played,
    );

Finder _cardIn(Type area, CardFace face) => find.descendant(
  of: find.byType(area),
  matching: find.byWidgetPredicate(
    (w) => w is CardWidget && w.card.face == face,
  ),
);

Future<FakeGameMatchService> _start(WidgetTester tester) async {
  final backend = FakeGameMatchService();
  await tester.pumpWidget(
    MaterialApp(
      home: GameScreen(
        matchService: backend,
        sessionHandle: backend.sessionHandle,
        optionsStore: InMemoryGameOptionsStore(),
      ),
    ),
  );
  backend.emit(_table(cards: 14));
  await tester.pump();
  return backend;
}

/// Its time on screen starts once it has slid in.
Future<void> _snackBarGone(WidgetTester tester) async {
  await tester.pumpAndSettle();
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets("a person's play is at their seat first, like a bot's", (
    tester,
  ) async {
    final backend = await _start(tester);
    backend.emit(_table(cards: 13, played: _nine), revision: 2);
    await tester.pump();
    expect(_cardIn(PendingPlaySlot, CardFace.nine), findsOneWidget);
    expect(_cardIn(TrickDisplay, CardFace.nine), findsNothing);

    await tester.pump(const Duration(seconds: 1));
    expect(_cardIn(PendingPlaySlot, CardFace.nine), findsNothing);
    expect(_cardIn(TrickDisplay, CardFace.nine), findsOneWidget);
  });

  testWidgets('the screen catches up when plays come faster', (tester) async {
    final backend = await _start(tester);
    backend
      ..emit(_table(cards: 13, played: _nine), revision: 2)
      ..emit(_table(cards: 12, played: _ten), revision: 3)
      ..emit(_table(cards: 11, played: _nine), revision: 4);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    // The second one was skipped: the last is up already.
    expect(_cardIn(PendingPlaySlot, CardFace.nine), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(_cardIn(TrickDisplay, CardFace.nine), findsOneWidget);
  });

  testWidgets('tells when a bot takes over a person and when they return', (
    tester,
  ) async {
    final backend = await _start(tester);
    backend.emit(
      buildPlayerSnapshot(players: _players(bot: true)),
      revision: 2,
    );
    await tester.pump();
    expect(find.text('A bot now plays for Joana.'), findsOneWidget);
    await _snackBarGone(tester);

    backend.emit(buildPlayerSnapshot(players: _players()), revision: 3);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Joana is back.'), findsOneWidget);
  });

  testWidgets('tells the player once that a bot played for them', (
    tester,
  ) async {
    const message = 'You were offline, so a bot played for you.';
    final backend = await _start(tester);
    expect(find.text(message), findsNothing);
    backend.emit(_table(cards: 14), revision: 2, seatTakenWhileOffline: true);
    await tester.pump();
    expect(find.text(message), findsOneWidget);
    await _snackBarGone(tester);
    backend.emit(_table(cards: 14), revision: 3, seatTakenWhileOffline: true);
    await tester.pumpAndSettle();
    expect(find.text(message), findsNothing);
  });
}
