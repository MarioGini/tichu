part of 'headless.dart';

/// The round's result for the actor's team after every option of a play
/// decision, in the order of [PlayOptions]; null for those not rolled out
/// (action cap). `own` holds the team's own points in the same rollouts
/// (with `lead` they give both teams' points, for match-win targets).
typedef _RolloutValues = ({List<double?> lead, List<double?> own});

/// Exact counterfactual values ("rollout labels").
///
/// The round is forked once per choice, the choice is applied and the round
/// is played out with fresh, non-exploring agents. The deal is fixed and
/// the bots are deterministic, so the *differences* between the returned
/// values carry no card luck at all: they are the exact effect of the
/// choice under the current policies. Regressing a Q-net on them is one
/// step of rollout policy iteration (the acting net still only sees public
/// information; averaged over deals it learns E[Q | info state]).
extension _Rollouts on _HeadlessSimulator {
  /// Fresh bots for a playout, by seat (no labels are written for `--ai`).
  List<BotAgent> _rolloutBots() => [
    for (final (seat, ai) in ais.indexed) (ai as BotAi).bot.build(seat),
  ];

  /// Returns null when the decision is not worth labelling (forced move,
  /// finishing move available).
  Future<_RolloutValues?> _rolloutValues(
    GameEngineState state,
    GameSnapshot snapshot,
    GameAction chosen,
  ) async {
    final seat = state.seatOf(chosen.playerId);
    final options = PlayOptions.legal(snapshot, seat);
    final (:turns, :count) = (turns: options.turns, count: options.count);
    if (count < 2) return null;
    // Going out is a hard rule of every bot, not a learned decision.
    if (turns.any((t) => t.cards.length == snapshot.hands[seat].length)) {
      return null;
    }

    var indices = [for (var i = 0; i < count; i++) i];
    if (count > config.rolloutMaxActions) {
      final index = options.indexOf(chosen);
      indices = (indices..remove(index))..shuffle(random);
      indices = [
        if (index >= 0) index,
        ...indices.take(config.rolloutMaxActions - (index >= 0 ? 1 : 0)),
      ];
    }

    final lead = List<double?>.filled(count, null);
    final own = List<double?>.filled(count, null);
    for (final i in indices) {
      final fork = state.copy();
      final bots = _rolloutBots();
      simulationEngine.applyAction(
        fork,
        i < turns.length
            ? bots[seat].playActionFor(snapshot, turns[i])
            : PassAction(playerId: chosen.playerId),
      );
      await playOutRound(fork, bots);
      final (:us, :them) = _pointsFor(fork.score, seat);
      lead[i] = (us - them).toDouble();
      own[i] = us.toDouble();
    }
    return (lead: lead, own: own);
  }

  static ({int us, int them}) _pointsFor(ScoreState score, int seat) =>
      seat.isEven
      ? (us: score.teamOneRound, them: score.teamTwoRound)
      : (us: score.teamTwoRound, them: score.teamOneRound);

  /// [chosen] first, then up to [_Config.schupfCandidates] - 1 random others
  /// from [SchupfFeatures.candidates]: a strong card to the partner, low
  /// cards to the opponents within the bomb-safety parity convention.
  List<SchupfAction> _schupfCandidates(List<Card> hand, SchupfAction chosen) {
    final others = [
      for (final (l, p, r) in SchupfFeatures.candidates(
        hand,
        extended: config.schupfExtended || config.schupfLabelExtended,
      ))
        if (!(sameCard(hand[l], chosen.toLeft) &&
            sameCard(hand[p], chosen.toPartner) &&
            sameCard(hand[r], chosen.toRight)))
          _Decisions._schupfOf(chosen.playerId, [hand[l], hand[p], hand[r]]),
    ]..shuffle(random);
    return [chosen, ...others.take(config.schupfCandidates - 1)];
  }

  /// The end of the round after each of the [candidates] of [seat]: [round
  /// lead of my team, my team went out first (1/0), double win (1 mine / -1
  /// theirs / 0), my call, partner's call, best opponent call]. Call codes:
  /// 0 none, 1 Tichu lost, 2 Tichu made, 3 Grand Tichu lost, 4 Grand Tichu
  /// made. The calls that follow show a pass's effect on the others' play.
  Future<List<List<int>>> _schupfOutcomes(
    GameEngineState state,
    int seat,
    List<SchupfAction> candidates,
  ) async {
    final outcomes = <List<int>>[];
    for (final candidate in candidates) {
      final fork = state.copy();
      simulationEngine.applyAction(fork, candidate);
      await playOutRound(fork, _rolloutBots());
      final score = fork.score;
      final first = score.finishOrder.first;
      final firstMine = first.isEven == seat.isEven;
      int callCode(int seat) => switch (score.tichuCalls[seat]) {
        TichuCall.none => 0,
        final call => call.index * 2 - (seat == first ? 0 : 1),
      };
      final (:us, :them) = _pointsFor(score, seat);
      outcomes.add([
        us - them,
        if (firstMine) 1 else 0,
        if (!score.rounds.last.isMatch) 0 else if (firstMine) 1 else -1,
        callCode(seat),
        callCode((seat + 2) % 4),
        max(callCode((seat + 1) % 4), callCode((seat + 3) % 4)),
      ]);
    }
    return outcomes;
  }
}
