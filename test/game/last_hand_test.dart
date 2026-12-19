import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/last_hand.dart';
import 'package:tichu/game/scoring/score_tracker.dart';

import '../utils/test_game_fixtures.dart';

void main() {
  test('the last hand is known whoever is last', () {
    for (final last in [testOpponentRightId, testHumanId]) {
      final lastHand = lastHandOf(
        buildRoundEndSnapshot(last: last),
        testHumanId,
      )!;
      expect(lastHand.player.id, last);
      expect(lastHand.cards, testLastHand);
    }
  });

  test('no last hand after a double win or during the round', () {
    final doubleWin = buildRoundEndSnapshot(
      last: testOpponentRightId,
      endType: RoundEndType.match,
    );
    expect(lastHandOf(doubleWin, testHumanId), isNull);
    expect(lastHandOf(buildPlayerSnapshot(), testHumanId), isNull);
  });
}
