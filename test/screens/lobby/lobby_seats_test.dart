import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/screens/lobby/lobby_seats.dart';
import 'package:tichu/theme/team_colors.dart';

GameLobbySeatSnapshot _seated(int seat, String name, {String? playerId}) =>
    GameLobbySeatSnapshot(
      seat: seat,
      state: GameLobbySeatState.occupied,
      playerId: playerId ?? 'p$seat',
      displayName: name,
    );

Future<void> _pumpGrid(WidgetTester tester, String localPlayerId) async {
  tester.view.physicalSize = const Size(360, 700);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: LobbySeatGrid(
          seats: [
            _seated(0, 'Partner'),
            _seated(1, 'Bob'),
            _seated(2, 'Me'),
            const GameLobbySeatSnapshot(seat: 3),
          ],
          localPlayerId: localPlayerId,
          onClaim: (_) {},
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('the local player sits at the bottom, the partner opposite', (
    tester,
  ) async {
    await _pumpGrid(tester, 'p2');

    final me = tester.getCenter(find.text('Me'));
    final partner = tester.getCenter(find.text('Partner'));
    // Seat order runs counter-clockwise, as in the game: the next seat
    // (here the open seat 4) is on the right, the previous one on the left.
    final left = tester.getCenter(find.text('Bob'));
    final right = tester.getCenter(find.text('Open seat'));

    expect(partner.dy, lessThan(left.dy));
    expect(left.dy, lessThan(me.dy));
    expect(left.dy, right.dy);
    expect(left.dx, lessThan(partner.dx));
    expect(right.dx, greaterThan(partner.dx));
  });

  testWidgets('before sitting down, seat 1 is at the bottom', (tester) async {
    await _pumpGrid(tester, 'spectator');

    expect(
      tester.getCenter(find.text('Partner')).dy,
      greaterThan(tester.getCenter(find.text('Me')).dy),
    );
  });

  testWidgets('open and occupied seats are the same size', (tester) async {
    await _pumpGrid(tester, 'p2');

    final sizes = tester
        .widgetList<LobbySeatCard>(find.byType(LobbySeatCard))
        .map((card) => tester.getSize(find.byWidget(card)))
        .toSet();
    expect(sizes, hasLength(1));
  });

  testWidgets("teams are named and coloured from the local player's side", (
    tester,
  ) async {
    await _pumpGrid(tester, 'p2');

    expect(find.text('Your team'), findsNWidgets(2));
    expect(find.text('Other team'), findsNWidgets(2));
    final ours = tester.widget<Text>(find.text('Your team').first);
    final theirs = tester.widget<Text>(find.text('Other team').first);
    expect(ours.style?.color, TeamColors.ours);
    expect(theirs.style?.color, TeamColors.theirs);
  });

  testWidgets('before sitting down, teams are numbered', (tester) async {
    await _pumpGrid(tester, 'spectator');

    expect(find.text('Team 1'), findsNWidgets(2));
    expect(find.text('Team 2'), findsNWidgets(2));
    expect(find.text('Your team'), findsNothing);
  });
}
