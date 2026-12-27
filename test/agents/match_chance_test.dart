import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/match_chance.dart';
import 'package:tichu/agents/nn/value_transformer.dart';
import 'package:tichu/game/scoring/score_state.dart';

/// A round certain to end with [first] out first and [last] last (relative
/// seats), at card-point difference [diff].
RoundOutcome _ends(int first, int last, double diff) {
  final c = 2 + 4 * first + last;
  return RoundOutcome(
    Float64List(outcomeClasses)..[c] = 1,
    Float64List(outcomeClasses)..[c] = diff,
  );
}

const _noCalls = [0, 0, 0, 0];

void main() {
  test('at an even score a point of lead counts about one', () {
    const even = MatchChance(0, 0);
    expect(even.lead(50, 50), closeTo(0, 0.5));
    expect(even.lead(100, 0), closeTo(100, 5));
    expect(even.lead(0, 100), closeTo(-even.lead(100, 0), 0.5));
  });

  test('once the match is won, more points add nothing', () {
    const ahead = MatchChance(900, 200);
    expect(ahead.lead(100, 0), ahead.lead(300, -100));
    expect(ahead.lead(100, 0), greaterThan(ahead.lead(95, 5)));
  });

  test('both past the target: the higher total wins', () {
    const close = MatchChance(950, 960);
    expect(close.lead(70, 30), greaterThan(0));
    expect(close.lead(50, 50), lessThan(0));
  });

  test('another target counts by the distance to it', () {
    ScoreState score(int target, int one, int two) =>
        ScoreState.initial(targetScore: target)
            .copyWith(teamOneTotal: one, teamTwoTotal: two);
    final short = MatchChance.of(score(500, 400, 100), 0);
    final long = MatchChance.of(score(1000, 900, 600), 0);
    expect(short.lead(60, 40), long.lead(60, 40));
    expect(
      MatchChance.of(score(1000, 900, 600), 1).lead(40, 60),
      closeTo(-long.lead(60, 40), 0.5),
    );
  });

  group('expectedLead of a certain outcome is the lead of its points', () {
    const chance = MatchChance(300, 550);

    test('a normal round and a double victory', () {
      expect(
        chance.expectedLead(_ends(1, 0, 20), bonus: _noCalls),
        closeTo(chance.lead(60, 40), 1e-9),
      );
      final double = RoundOutcome(
        Float64List(outcomeClasses)..[1] = 1,
        Float64List(outcomeClasses),
      );
      expect(
        chance.expectedLead(double, bonus: _noCalls),
        closeTo(chance.lead(0, 200), 1e-9),
      );
    });

    test('a call wins its bonus when its seat goes out first', () {
      const bonus = [100, 0, 0, 200];
      expect(
        chance.expectedLead(_ends(0, 1, 0), bonus: bonus),
        closeTo(chance.lead(150, -150), 1e-9),
      );
      expect(
        chance.expectedLead(_ends(3, 0, 0), bonus: bonus),
        closeTo(chance.lead(-50, 250), 1e-9),
      );
    });

    test('a known first out overrides the prediction', () {
      expect(
        chance.expectedLead(_ends(0, 1, 0), bonus: [100, 0, 0, 0], firstOut: 2),
        closeTo(chance.lead(-50, 50), 1e-9),
      );
    });
  });
}
