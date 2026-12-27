import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';

Card _card(CardFace face, CardColor color) => Card(face, color);

/// A round in which the seats of [tricks] won that many points and the
/// seats of [calls] called; the seats go out in [order], and the last one is
/// left with [lastHand].
ScoreState _round({
  Map<int, int> tricks = const {},
  Map<int, TichuCall> calls = const {},
  List<int> order = const [0, 1, 2, 3],
  List<Card> lastHand = const [],
  ScoreState from = const ScoreState(),
}) {
  var score = from.newRound();
  tricks.forEach((seat, points) => score = score.withTrick(seat, points));
  calls.forEach((seat, call) => score = score.withCall(seat, call));
  for (final seat in order.take(3)) {
    score = score.withFinished(seat);
  }
  return score.withRoundEnd([
    for (var seat = 0; seat < 4; seat++)
      if (seat == order.last) Hand(lastHand) else Hand.empty,
  ]);
}

void main() {
  group('ScoreState.withRoundEnd', () {
    test('the last player gives their tricks to the first and their hand to '
        'the opponents', () {
      final score = _round(
        tricks: {0: 15, 1: 25, 2: 10, 3: -15},
        lastHand: [
          _card(CardFace.five, CardColor.red),
          _card(CardFace.five, CardColor.green),
        ],
      );

      expect(score.roundComplete, isTrue);
      expect(score.teamOneRound, 15 + 10 - 15 + 10);
      expect(score.teamTwoRound, 25);
      expect((score.teamOneTotal, score.teamTwoTotal), (20, 25));
      final round = score.rounds.single;
      expect((round.teamOneCardPoints, round.teamTwoCardPoints), (20, 25));
      expect(round.roundEndType, RoundEndType.normal);
    });

    test("last player is the first player's partner: tricks stay in the team, "
        'hand goes to the opponents', () {
      final score = _round(
        tricks: {1: 10, 2: 20},
        order: [0, 1, 3, 2],
        lastHand: [
          _card(CardFace.ten, CardColor.blue),
          _card(CardFace.five, CardColor.green),
        ],
      );
      expect((score.teamOneRound, score.teamTwoRound), (20, 10 + 15));
    });

    test('applies Tichu and Grand Tichu bonuses', () {
      final score = _round(
        calls: {0: TichuCall.tichu, 1: TichuCall.grandTichu},
      );
      expect((score.teamOneRound, score.teamTwoRound), (100, -200));
      final round = score.rounds.single;
      expect((round.teamOneBonusPoints, round.teamTwoBonusPoints), (100, -200));
    });

    test('a double win scores 200 whatever the cards', () {
      final score = _round(
        tricks: {0: 10, 1: 10, 2: 5, 3: 25},
        order: [0, 2, 1, 3],
      );
      expect((score.teamOneRound, score.teamTwoRound), (200, 0));
      final round = score.rounds.single;
      expect((round.teamOneCardPoints, round.teamTwoCardPoints), (0, 0));
      expect(round.roundEndType, RoundEndType.match);
    });

    test('adds the players who never went out to the finish order', () {
      final score = const ScoreState()
          .withFinished(1)
          .withFinished(3)
          .withRoundEnd(List.filled(4, Hand.empty));
      expect(score.finishOrder, [1, 3, 0, 2]);
      expect(score.teamTwoRound, 200);
    });

    for (final (name, calls, order, one, two) in [
      ('a lost Tichu', {0: TichuCall.tichu}, [1, 0, 2, 3], -100, 0),
      (
        'only the first player out makes the call, also in the winning team',
        {0: TichuCall.tichu, 2: TichuCall.grandTichu},
        [0, 1, 2, 3],
        100 - 200,
        0,
      ),
      (
        'both lost calls of a team',
        {1: TichuCall.tichu, 3: TichuCall.grandTichu},
        [0, 1, 2, 3],
        0,
        -300,
      ),
    ]) {
      test('bonus: $name', () {
        final round = _round(calls: calls, order: order).rounds.single;
        expect((round.teamOneCardPoints, round.teamTwoCardPoints), (0, 0));
        expect(
          (round.teamOneBonusPoints, round.teamTwoBonusPoints),
          (one, two),
        );
        expect((round.teamOnePoints, round.teamTwoPoints), (one, two));
      });
    }

    test('a double win with a missed Tichu by the second nets 100', () {
      final score = _round(calls: {0: TichuCall.tichu}, order: [2, 0, 1, 3]);
      expect((score.teamOneRound, score.teamTwoRound), (100, 0));
      expect(score.rounds.single.teamOneBonusPoints, -100);
    });
  });

  test('a new round keeps the totals and forgets the rest', () {
    final next = _round(
      calls: {0: TichuCall.tichu},
      order: [0, 2, 1, 3],
    ).newRound();
    expect(next.roundNumber, 2);
    expect(next.roundComplete, isFalse);
    expect(next.teamOneTotal, 300);
    expect((next.teamOneRound, next.teamTwoRound), (0, 0));
    expect(next.tichuCalls, ScoreState.noCalls);
    expect(next.finishOrder, isEmpty);
  });

  group('the match ends', () {
    test('when a team reaches the target', () {
      final score = _round(
        order: [0, 2, 1, 3],
        from: const ScoreState(targetScore: 200),
      );
      expect(score.gameComplete, isTrue);
      expect(score.winningTeam, 0);
    });

    test('for the higher total when both teams reach it', () {
      final score = _round(
        tricks: {0: 40, 1: 60},
        from: const ScoreState(targetScore: 40),
      );
      expect(score.gameComplete, isTrue);
      expect(score.winningTeam, 1);
    });

    test('not on a tie: play goes on until one team leads', () {
      final tie = _round(
        tricks: {0: 50, 1: 50},
        from: const ScoreState(targetScore: 40),
      );
      expect(tie.gameComplete, isFalse);
      expect(tie.winningTeam, isNull);
      final next = _round(tricks: {0: 60, 1: 40}, from: tie);
      expect((next.teamOneTotal, next.teamTwoTotal), (110, 90));
      expect(next.winningTeam, 0);
    });
  });

  ScoreState score({
    TichuCall a = TichuCall.none,
    TichuCall b = TichuCall.none,
    int round = 1,
  }) => ScoreState(
    roundNumber: round,
    tichuCalls: [a, b, TichuCall.none, TichuCall.none],
  );

  test('a call is new once', () {
    final called = score(a: TichuCall.tichu);
    expect(called.newCallSince(score()), TichuCall.tichu);
    expect(called.newCallSince(called), TichuCall.none);
  });

  test('a Grand Tichu outranks a Tichu called with it', () {
    final called = score(a: TichuCall.grandTichu, b: TichuCall.tichu);
    expect(called.newCallSince(score()), TichuCall.grandTichu);
  });

  test('the same call in the next round is new', () {
    final next = score(a: TichuCall.tichu, round: 2);
    expect(next.newCallSince(score(a: TichuCall.tichu)), TichuCall.tichu);
    expect(
      score(round: 2).newCallSince(score(a: TichuCall.tichu)),
      TichuCall.none,
    );
  });
}
