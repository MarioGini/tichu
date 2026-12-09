import 'package:material_ui/material_ui.dart';

import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/screens/scoreboard/scoreboard_colors.dart';

/// Compact team score shown in the game's app bar: our score (mint) and
/// theirs (amber) either side of a hairline, with the round number and
/// target score underneath. The trailing team's score is dimmed.
class ScoreBar extends StatelessWidget {
  const ScoreBar({
    super.key,
    required this.scoreState,
    required this.isTeamOne,
  });

  final ScoreState scoreState;

  /// Whether the local player is on team one (even seats).
  final bool isTeamOne;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final us = isTeamOne ? scoreState.teamOneTotal : scoreState.teamTwoTotal;
    final them = isTeamOne ? scoreState.teamTwoTotal : scoreState.teamOneTotal;
    final figure = theme.textTheme.titleLarge?.copyWith(
      fontWeight: FontWeight.w800,
      height: 1.1,
      letterSpacing: 0.2,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    Widget score(int value, int other, Color color, TextAlign align) =>
        SizedBox(
          width: 52,
          child: Text(
            '$value',
            textAlign: align,
            style: figure?.copyWith(
              color: value >= other ? color : color.withValues(alpha: 0.55),
            ),
          ),
        );

    return Semantics(
      label:
          'Score: us $us, them $them. '
          'Round ${scoreState.roundNumber}, playing to '
          '${scoreState.targetScore}',
      excludeSemantics: true,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 5),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.black.withValues(alpha: 0.38),
                Colors.black.withValues(alpha: 0.22),
              ],
            ),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.25),
                blurRadius: 10,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  score(us, them, scoreboardTeamColors[0], TextAlign.right),
                  Container(
                    width: 1,
                    height: 20,
                    margin: const EdgeInsets.symmetric(horizontal: 12),
                    color: Colors.white24,
                  ),
                  score(them, us, scoreboardTeamColors[1], TextAlign.left),
                ],
              ),
              const SizedBox(height: 1),
              Text(
                'ROUND ${scoreState.roundNumber}  ·  TO '
                '${scoreState.targetScore}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: Colors.white54,
                  fontSize: 9.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 1.1,
                  height: 1.1,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
