import 'dart:typed_data';

import 'package:tichu/agents/match_chance_table.dart';
import 'package:tichu/agents/nn/value_transformer.dart';
import 'package:tichu/game/scoring/score_state.dart';

/// Scores the end of a round by the chance of winning the match, not by
/// its points: a team far ahead plays safe, one far behind takes risks.
///
/// The chances come from [matchChanceTable], for matches to 1000 points;
/// with another target the totals count by how far they are from it.
class MatchChance {
  /// The totals before the round, of the team this scores for and of the
  /// other one, moved to a target of 1000.
  final double ours;
  final double theirs;

  const MatchChance(this.ours, this.theirs);

  /// For [team] (0: team one) at the totals in [score].
  factory MatchChance.of(ScoreState score, int team) {
    final shift = _target - score.targetScore;
    final one = score.teamOneTotal + shift;
    final two = score.teamTwoTotal + shift;
    return team == 0 ? MatchChance(one, two) : MatchChance(two, one);
  }

  static const _low = -500.0;
  static const _step = 50.0;
  static const _target = 1000.0;

  /// The table, row by row.
  static final Float64List _table = Float64List.fromList([
    for (final row in matchChanceTable.split('\n'))
      for (final p in row.split(' ')) int.parse(p) / 10000,
  ]);
  static final int _size = matchChanceTable.split('\n').length;

  /// The value of a round that gives us [us] and them [them] points.
  double lead(double us, double them) =>
      _asLead(_chance(ours + us, theirs + them));

  /// The expected [lead] of a round predicted as [outcome], with the call
  /// [bonus] of each seat (self, left, partner, right) and the seat
  /// already out first ([firstOut]).
  double expectedLead(
    RoundOutcome outcome, {
    required List<int> bonus,
    int? firstOut,
  }) {
    final first = outcome.writeFirstOut(_first);
    var chance = 0.0;
    for (var side = 0; side < 2; side++) {
      final p = side == 0 ? outcome.doubleUs : outcome.doubleThem;
      final both = first[side] + first[side + 2];
      final share = both > 0 ? first[side] / both : 0.5;
      final us = side == 0 ? 200.0 : 0.0;
      final them = side == 0 ? 0.0 : 200.0;
      chance += _part(p * share, us, them, firstOut ?? side, bonus);
      chance += _part(p * (1 - share), us, them, firstOut ?? side + 2, bonus);
    }
    for (var c = 2; c < outcomeClasses; c++) {
      final difference = outcome.difference[c];
      final half =
          (difference < -150.0
              ? -150.0
              : difference > 150.0
              ? 150.0
              : difference) /
          2;
      chance += _part(
        outcome.probability[c],
        50 + half,
        50 - half,
        firstOut ?? (c - 2) ~/ 4,
        bonus,
      );
    }
    return _asLead(chance);
  }

  /// Scratch of [expectedLead].
  static final Float64List _first = Float64List(4);

  /// The part of an outcome of probability [p] in the expected chance:
  /// [us] and [them] round points and seat [out] first out.
  double _part(double p, double us, double them, int out, List<int> bonus) {
    if (p <= 0) return 0;
    return p *
        _chance(
          ours + us + _calls(bonus, out, 0),
          theirs + them + _calls(bonus, out, 1),
        );
  }

  /// The call points of the team of seats [a] and [a] + 2.
  static int _calls(List<int> bonus, int out, int a) =>
      (out == a ? bonus[a] : -bonus[a]) +
      (out == a + 2 ? bonus[a + 2] : -bonus[a + 2]);

  /// [chance] in round points, the scale the search's settings are in:
  /// divided by what a point of lead is worth at the totals.
  double _asLead(double chance) {
    final gain =
        (_chance(_up(ours), theirs - 50) - _chance(ours - 50, _up(theirs))) /
        200;
    return (chance - 0.5) /
        (gain < 1e-4
            ? 1e-4
            : gain > 1.0
            ? 1.0
            : gain);
  }

  static double _up(double total) {
    final up = total + 50;
    return up < _low
        ? _low
        : up > _target - 1
        ? _target - 1
        : up;
  }

  /// The chance of winning at two totals: 0 or 1 when the match is over,
  /// else linear between the table's entries.
  static double _chance(double ours, double theirs) {
    if ((ours >= _target || theirs >= _target) && ours != theirs) {
      return ours > theirs ? 1 : 0;
    }
    final x = _position(ours);
    final y = _position(theirs);
    final i = _cell(x);
    final j = _cell(y);
    final u = x - i;
    final v = y - j;
    final at = i * _size + j;
    final next = at + _size;
    final low = _table[at] * (1 - v) + _table[at + 1] * v;
    final high = _table[next] * (1 - v) + _table[next + 1] * v;
    return low * (1 - u) + high * u;
  }

  /// [total] on the table's axis, and the cell it is in.
  static double _position(double total) {
    final x = (total - _low) / _step;
    final last = (_size - 1).toDouble();
    return x < 0.0
        ? 0.0
        : x > last
        ? last
        : x;
  }

  static int _cell(double x) {
    final i = x.toInt();
    return i > _size - 2 ? _size - 2 : i;
  }
}
