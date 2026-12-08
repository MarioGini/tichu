import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/player_view_hands.dart';
import 'package:tichu/game/record/game_record_replay.dart';
import 'package:tichu/game/simulation.dart';
import 'package:tichu/game/turn/tichu_data.dart';

void main() {
  test('opponents get exactly the cards the player has not seen', () {
    // Cards 0-55 dealt in order, everyone passes their last three, seat 3
    // leads the MahJong (`0`) and seat 0 plays the 2 green (`A`).
    const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123';
    final schupf = StringBuffer();
    for (var seat = 0; seat < 4; seat++) {
      schupf.write(alphabet.substring(seat * 14 + 11, seat * 14 + 14));
    }
    final players = [
      for (var seat = 0; seat < 4; seat++)
        GamePlayer(
          id: 'p$seat',
          name: 'p$seat',
          seat: seat,
          type: PlayerType.automated,
        ),
    ];
    final state = replayGameRecord(
      engine: simulationEngine,
      players: players,
      rounds: ['$alphabet${schupf}0,A'],
    );
    final full = simulationEngine.buildSnapshot(state);
    final view = simulationEngine.buildPlayerSnapshot(full, 'p0');
    expect(view.playedCards, hasLength(2));

    final hands = handsFromPlayerView(view, 'p0', view.hand);
    Set<(CardFace, CardColor)> held(Map<String, List<Card>> byPlayer) => {
      for (final e in byPlayer.entries)
        if (e.key != 'p0')
          for (final c in e.value) (c.face, c.color),
    };
    expect(held(hands), held(full.hands));
    for (final id in ['p1', 'p2', 'p3']) {
      expect(hands[id], hasLength(full.hands[id]!.length));
    }
  });
}
