import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/simulation.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/player_view_hands.dart';
import 'package:tichu/game/record/game_record_replay.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/services/transport/game_json.dart';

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
    final full = GameSnapshot.of(state);
    final view = full.viewOf(0);
    expect(view.playedCards, hasLength(2));
    // Sent over the network; an older server leaves the field out.
    final json = playerSnapshotToJson(view);
    expect(playerSnapshotFromJson(json).playedCards, hasLength(2));
    expect(
      playerSnapshotFromJson({...json}..remove('playedCards')).playedCards,
      isNull,
    );

    final hands = handsFromPlayerView(view, 0, view.hand);
    Set<(CardFace, CardColor)> held(List<Hand> hands) => {
      for (final hand in hands.skip(1))
        for (final c in hand) (c.face, c.color),
    };
    expect(held(hands), held(full.hands));
    expect(hands.first, view.hand);
    expect(
      hands.map((hand) => hand.length),
      full.hands.map((hand) => hand.length),
    );
  });
}
