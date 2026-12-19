import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/card_identifiers.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/last_hand.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import '../utils/test_game_fixtures.dart';

final _left = [
  Card(CardFace.phoenix, CardColor.special),
  Card(CardFace.king, CardColor.red),
  Card(CardFace.five, CardColor.blue),
];

PlayerSnapshot _roundEnd({
  required String last,
  RoundEndType endType = RoundEndType.normal,
}) {
  final order = [
    for (final player in testPlayers)
      if (player.id != last) player.id,
    last,
  ];
  return buildPlayerSnapshot(
    hand: last == testHumanId ? _left : const [],
    opponentCardCounts: {
      for (final id in order)
        if (id != testHumanId) id: id == last ? _left.length : 0,
    },
    playedCards: [
      for (final card in cardIdentifiers.values)
        if (!_left.contains(card)) card,
    ],
    scoreState: ScoreState.initial().copyWith(
      roundComplete: true,
      finishOrder: order,
      rounds: [
        RoundScore(
          roundNumber: 1,
          teamOnePoints: 50,
          teamTwoPoints: 50,
          teamOneCardPoints: 50,
          teamTwoCardPoints: 50,
          teamOneBonusPoints: 0,
          teamTwoBonusPoints: 0,
          finishOrder: order,
          roundEndType: endType,
        ),
      ],
    ),
  );
}

void main() {
  test('the last hand is known whoever is last', () {
    for (final last in [testOpponentRightId, testHumanId]) {
      final lastHand = lastHandOf(_roundEnd(last: last), testHumanId)!;
      expect(lastHand.player.id, last);
      expect(lastHand.cards, _left);
    }
  });

  test('no last hand after a double win or during the round', () {
    final doubleWin = _roundEnd(
      last: testOpponentRightId,
      endType: RoundEndType.match,
    );
    expect(lastHandOf(doubleWin, testHumanId), isNull);
    expect(lastHandOf(buildPlayerSnapshot(), testHumanId), isNull);
  });
}
