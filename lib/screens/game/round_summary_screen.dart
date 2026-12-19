import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tichu/game/last_hand.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/screens/game/widgets/last_hand_view.dart';
import 'package:tichu/theme/team_colors.dart';
import 'package:tichu/widgets/game_gradient_background.dart';

/// The scores after a round. "Start next round" tells the table this player
/// is ready; the summary then waits, with the button disabled, until the
/// game screen closes it when the next round is dealt (after every player
/// at the table pressed it).
class RoundSummaryScreen extends StatefulWidget {
  const RoundSummaryScreen({
    super.key,
    required this.scoreState,
    required this.onBackHome,
    this.localTeam = 0,
    this.onStartNextRound,
    this.awaitingPlayers,
    this.lastHand,
  });

  final ScoreState scoreState;
  final VoidCallback onBackHome;

  /// The local player's team (0 = even seats, 1 = odd seats).
  final int localTeam;
  final Future<void> Function()? onStartNextRound;

  /// Names of the other players who have not pressed "Start next round"
  /// yet; named while this player waits for them.
  final ValueListenable<List<String>>? awaitingPlayers;

  /// The cards left at the round's end; null when they do not count.
  final LastHand? lastHand;

  @override
  State<RoundSummaryScreen> createState() => _RoundSummaryScreenState();
}

class _RoundSummaryScreenState extends State<RoundSummaryScreen> {
  /// Whether this player pressed "Start next round" and the others have not
  /// all done so yet.
  bool _waiting = false;

  Future<void> _startNextRound() async {
    final startNextRound = widget.onStartNextRound;
    if (startNextRound == null) return;
    setState(() => _waiting = true);
    try {
      await startNextRound();
    } on Exception catch (error) {
      // E.g. the host stopped answering: say so, and let the player try
      // again (Leave game leaves).
      if (!mounted) return;
      setState(() => _waiting = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  Widget _waitingLabel() {
    Widget label(List<String> names) => Text(
      names.isEmpty
          ? 'Waiting for other players…'
          : 'Waiting for ${_joinNames(names)}…',
      overflow: TextOverflow.ellipsis,
    );
    final awaiting = widget.awaitingPlayers;
    if (awaiting == null) return label(const []);
    return ValueListenableBuilder(
      valueListenable: awaiting,
      builder: (context, names, _) => label(names),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scoreState = widget.scoreState;
    final localTeam = widget.localTeam;
    final onBackHome = widget.onBackHome;
    final isMatchComplete = scoreState.gameComplete;
    final winningTeam = scoreState.winningTeam;
    final winnerLabel = switch (winningTeam) {
      null => "It's a tie!",
      final team when team == localTeam => 'Your team wins!',
      _ => 'Other team wins!',
    };

    return PopScope(
      canPop: false,
      child: Scaffold(
        body: GameGradientBackground(
          child: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                // Scrolls when many rounds (or a landscape phone) make the
                // table taller than the screen.
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 430),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            isMatchComplete
                                ? 'Match complete'
                                : 'Round ${scoreState.roundNumber} complete',
                            style: Theme.of(context).textTheme.titleLarge,
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 12),
                          _ScoreSummaryTable(
                            scoreState: scoreState,
                            localTeam: localTeam,
                          ),
                          if (widget.lastHand case final lastHand?) ...[
                            const SizedBox(height: 12),
                            LastHandView(
                              lastHand: lastHand,
                              localTeam: localTeam,
                            ),
                          ],
                          if (isMatchComplete) ...[
                            const SizedBox(height: 12),
                            Text('Target: ${scoreState.targetScore} points'),
                            const SizedBox(height: 8),
                            Text(
                              winnerLabel,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ],
                          const SizedBox(height: 16),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton(
                              onPressed: isMatchComplete
                                  ? onBackHome
                                  : (_waiting ? null : _startNextRound),
                              child: isMatchComplete
                                  ? const Text('Back to home')
                                  : _waiting
                                  ? Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const SizedBox.square(
                                          dimension: 16,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Flexible(child: _waitingLabel()),
                                      ],
                                    )
                                  : const Text('Start next round'),
                            ),
                          ),
                          if (!isMatchComplete) ...[
                            const SizedBox(height: 8),
                            // A way out when the next round cannot start,
                            // e.g. the host is gone.
                            TextButton(
                              onPressed: onBackHome,
                              child: const Text('Leave game'),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ScoreSummaryTable extends StatelessWidget {
  const _ScoreSummaryTable({required this.scoreState, required this.localTeam});

  final ScoreState scoreState;
  final int localTeam;

  @override
  Widget build(BuildContext context) {
    if (scoreState.rounds.isEmpty) {
      return const Text('No scoring data yet.');
    }

    final theme = Theme.of(context);
    final headerStyle = theme.textTheme.labelLarge?.copyWith(
      color: Colors.white70,
    );
    final numberStyle = theme.textTheme.bodyMedium?.copyWith(
      color: Colors.white,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final totalStyle = theme.textTheme.titleMedium?.copyWith(
      color: Colors.white,
      fontWeight: FontWeight.w800,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final usFirst = localTeam == 0;
    int us(int one, int two) => usFirst ? one : two;
    int them(int one, int two) => usFirst ? two : one;

    final rows = <TableRow>[
      TableRow(
        children: [
          _ScoreSummaryCell('Round', style: headerStyle),
          _ScoreSummaryCell(
            'Your team',
            style: headerStyle?.copyWith(color: TeamColors.ours),
          ),
          _ScoreSummaryCell(
            'Other team',
            style: headerStyle?.copyWith(color: TeamColors.theirs),
          ),
        ],
      ),
      ...scoreState.rounds.map(
        (round) => TableRow(
          children: [
            _ScoreSummaryCell('${round.roundNumber}', style: numberStyle),
            _ScoreSummaryCell(
              '${us(round.teamOnePoints, round.teamTwoPoints)}',
              style: numberStyle,
            ),
            _ScoreSummaryCell(
              '${them(round.teamOnePoints, round.teamTwoPoints)}',
              style: numberStyle,
            ),
          ],
        ),
      ),
      TableRow(
        decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.08)),
        children: [
          _ScoreSummaryCell('Total', style: totalStyle),
          _ScoreSummaryCell(
            '${us(scoreState.teamOneTotal, scoreState.teamTwoTotal)}',
            style: totalStyle?.copyWith(color: Colors.greenAccent),
          ),
          _ScoreSummaryCell(
            '${them(scoreState.teamOneTotal, scoreState.teamTwoTotal)}',
            style: totalStyle?.copyWith(color: Colors.orangeAccent),
          ),
        ],
      ),
    ];

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.28),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white12),
      ),
      child: Table(
        columnWidths: const {
          0: FlexColumnWidth(0.8),
          1: FlexColumnWidth(),
          2: FlexColumnWidth(),
        },
        border: const TableBorder(
          horizontalInside: BorderSide(color: Colors.white10),
        ),
        children: rows,
      ),
    );
  }
}

class _ScoreSummaryCell extends StatelessWidget {
  const _ScoreSummaryCell(this.text, {this.style});

  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    child: Text(text, style: style, textAlign: TextAlign.center),
  );
}

/// "Joana", "Joana and Ben", "Joana, Ben and Lea".
String _joinNames(List<String> names) => names.length < 2
    ? names.join()
    : '${names.sublist(0, names.length - 1).join(', ')} and ${names.last}';
