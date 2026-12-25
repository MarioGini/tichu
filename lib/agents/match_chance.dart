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

  static final List<List<double>> _table = [
    for (final row in matchChanceTable.split('\n'))
      [for (final p in row.split(' ')) int.parse(p) / 10000],
  ];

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
    final first = outcome.firstOut;
    var chance = 0.0;
    void add(double p, double us, double them, int seat) {
      if (p <= 0) return;
      final out = firstOut ?? seat;
      int calls(int a) =>
          (out == a ? bonus[a] : -bonus[a]) +
          (out == a + 2 ? bonus[a + 2] : -bonus[a + 2]);
      chance += p * _chance(ours + us + calls(0), theirs + them + calls(1));
    }

    for (final (side, p) in [outcome.doubleUs, outcome.doubleThem].indexed) {
      final both = first[side] + first[side + 2];
      final share = both > 0 ? first[side] / both : 0.5;
      final (us, them) = side == 0 ? (200.0, 0.0) : (0.0, 200.0);
      add(p * share, us, them, side);
      add(p * (1 - share), us, them, side + 2);
    }
    for (var c = 2; c < outcomeClasses; c++) {
      final half = outcome.difference[c].clamp(-150.0, 150.0) / 2;
      add(outcome.probability[c], 50 + half, 50 - half, (c - 2) ~/ 4);
    }
    return _asLead(chance);
  }

  /// [chance] in round points, the scale the search's settings are in:
  /// divided by what a point of lead is worth at the totals.
  double _asLead(double chance) {
    double up(double total) => (total + 50).clamp(_low, _target - 1);
    final gain =
        (_chance(up(ours), theirs - 50) - _chance(ours - 50, up(theirs))) / 200;
    return (chance - 0.5) / gain.clamp(1e-4, 1.0);
  }

  /// The chance of winning at two totals: 0 or 1 when the match is over,
  /// else linear between the table's entries.
  static double _chance(double ours, double theirs) {
    if ((ours >= _target || theirs >= _target) && ours != theirs) {
      return ours > theirs ? 1 : 0;
    }
    final (i, u) = _cell(ours);
    final (j, v) = _cell(theirs);
    double row(int k) => _table[k][j] * (1 - v) + _table[k][j + 1] * v;
    return row(i) * (1 - u) + row(i + 1) * u;
  }

  static (int, double) _cell(double total) {
    final last = _table.length - 1;
    final x = ((total - _low) / _step).clamp(0.0, last.toDouble());
    final i = x.floor().clamp(0, last - 1);
    return (i, x - i);
  }
}
