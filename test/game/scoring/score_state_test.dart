import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/scoring/score_state.dart';

void main() {
  ScoreState score(Map<String, TichuCall> calls, {int round = 1}) =>
      ScoreState.initial().copyWith(roundNumber: round, tichuCalls: calls);

  test('a call is new once', () {
    final called = score({'a': TichuCall.tichu, 'b': TichuCall.none});
    expect(called.newCallSince(score({})), TichuCall.tichu);
    expect(called.newCallSince(called), TichuCall.none);
  });

  test('a Grand Tichu outranks a Tichu called with it', () {
    final called = score({'a': TichuCall.grandTichu, 'b': TichuCall.tichu});
    expect(called.newCallSince(score({})), TichuCall.grandTichu);
  });

  test('the same call in the next round is new', () {
    final next = score({'a': TichuCall.tichu}, round: 2);
    expect(next.newCallSince(score({'a': TichuCall.tichu})), TichuCall.tichu);
    expect(
      score({}, round: 2).newCallSince(score({'a': TichuCall.tichu})),
      TichuCall.none,
    );
  });
}
