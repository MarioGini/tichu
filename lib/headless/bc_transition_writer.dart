part of 'headless.dart';

/// Emits one JSONL row per (state, action) decision the trained policy needs.
///
/// One row per play-phase decision where the actor has more than one legal
/// action and chose either a play or a pass. Rows look like:
///   {"episode": 1, "round": 2, "team": 0,
///    "state_features": [...stateFeatureCount floats...],
///    "legal_play_action_features": [[...actionFeatureCount...], ...],
///    "legal_play_chosen_index": 3}
///
/// The legal set is what `NnPlaySelectionStrategy` scores at inference
/// ([PlayOptions.legal]).
///
/// Decisions taken by ε-exploration are flagged `"explore": true` so BC can
/// skip them (they are not the behaviour policy's choice).
///
/// Bookkeeping rows carry no features:
///   {"episode": 1, "round_end": true, "round": 2,
///    "team_one_round": 35, "team_two_round": 65}
///   {"episode": 1, "episode_end": true, "winner": 0,
///    "team_one_total": 1005, "team_two_total": 870}
class _BcTransitionWriter {
  final IOSink output;
  final int episode;

  _BcTransitionWriter({required this.output, required this.episode});

  void _write(Map<String, Object?> row) =>
      output.writeln(jsonEncode({'episode': episode, ...row}));

  /// One row per schupf decision (features built in Python from it, see
  /// `SchupfFeatures`):
  ///   {"episode", "round", "team", "schupf": true, "hand": [slots...],
  ///    "left": slot, "partner": slot, "right": slot,
  ///    "context": [gt, tichu] × (me, partner, left, right), "explore"?}
  void emitSchupf(
    GameSnapshot snapshot,
    int seat,
    SchupfAction action, {
    required bool explored,
  }) => _write({
    'round': snapshot.scoreState.roundNumber,
    'team': seat % 2,
    'schupf': true,
    'oracle': _oracle(snapshot, seat),
    'hand': _slots(snapshot.hands[seat]),
    'left': cardSlot(action.toLeft),
    'partner': cardSlot(action.toPartner),
    'right': cardSlot(action.toRight),
    'context': SchupfFeatures.context(snapshot, seat),
    if (explored) 'explore': true,
  });

  /// One row per labelled schupf decision (`--schupf-rollout-rate`): the
  /// pre-exchange hands of all four players (me, left, partner, right),
  /// the candidate passes ([left, partner, right] slots; index 0 = the
  /// bot's own choice) and their exact outcomes (see `_schupfOutcomes`).
  void emitSchupfLabels(
    GameSnapshot snapshot,
    int seat,
    List<SchupfAction> candidates,
    List<List<int>> outcomes,
  ) => _write({
    'round': snapshot.scoreState.roundNumber,
    'team': seat % 2,
    'schupf_cf': true,
    'hands': [_slots(snapshot.hands[seat]), ..._oracle(snapshot, seat)],
    'context': SchupfFeatures.context(snapshot, seat),
    'cands': [for (final candidate in candidates) _slots(candidate.cards)],
    'out': outcomes,
  });

  /// [cardsAtFirstOut]: how many cards each seat still held when the first
  /// player went out.
  void emitRoundEnd(GameEngineState end, List<int> cardsAtFirstOut) {
    final score = end.score;
    final order = score.finishOrder;
    _write({
      'round_end': true,
      'round': score.roundNumber,
      'team_one_round': score.teamOneRound,
      'team_two_round': score.teamTwoRound,
      // Card points of the tricks each seat won (before the last player's
      // tricks go to the first player), and the card points left in the
      // last player's hand (they go to the opposing team).
      'trick_points_by_seat': score.playerRoundPoints,
      'last_hand_points': pointsForCards(end.hands[order.last]),
      // Teams (0 = even seats) in finishing order, for analysis.
      'finish_teams': [for (final seat in order) seat % 2],
      'finish_seats': order,
      'cards_left_at_first_out': cardsAtFirstOut,
      // Calls as [team, "tichu"|"grandTichu", succeeded (went out first),
      // seat].
      'calls': [
        for (final (seat, call) in score.tichuCalls.indexed)
          if (call != TichuCall.none)
            [seat % 2, call.name, order.first == seat, seat],
      ],
    });
  }

  void emitEpisodeEnd(ScoreState score) => _write({
    'episode_end': true,
    'done': score.gameComplete,
    'winner': score.winningTeam,
    'team_one_total': score.teamOneTotal,
    'team_two_total': score.teamTwoTotal,
  });

  /// The row of a play or pass (none when the play net has no such action).
  /// [step] is the index of the action in the round's game record
  /// (`--record-games`).
  void emitPlay(
    GameSnapshot snapshot,
    GameAction action, {
    required bool explored,
    required int? step,
    required _RolloutValues? rollouts,
    required bool describe,
  }) {
    final seat = snapshot.currentSeat;
    final options = PlayOptions.legal(snapshot, seat);
    final chosen = options.indexOf(action);
    if (chosen < 0) return;
    final encoder = FeatureEncoder(snapshot: snapshot, seat: seat);
    _write({
      'round': snapshot.scoreState.roundNumber,
      'step': ?step,
      'team': seat % 2,
      'seat': seat,
      if (explored) 'explore': true,
      'state_features': encoder.stateFeatures,
      'oracle': _oracle(snapshot, seat),
      'legal_play_action_features': options.features(encoder),
      'legal_play_chosen_index': chosen,
      'q_rollout': ?rollouts?.lead,
      'q_rollout_own': ?rollouts?.own,
      if (describe) 'desc': _describe(snapshot, seat, options),
    });
  }

  static List<int> _slots(Iterable<Card> cards) => [
    for (final card in cards) cardSlot(card),
  ];

  /// Perfect-information features for training only (PerfectDou-style
  /// oracle critic): card slots of the left opponent's, partner's and right
  /// opponent's current hands. Never used by the acting policy.
  static List<List<int>> _oracle(GameSnapshot snapshot, int seat) => [
    for (var k = 1; k < 4; k++) _slots(snapshot.hands[(seat + k) % 4]),
  ];

  /// Human-readable position for analysis (`--describe`): cards as rank
  /// tokens, seats relative to the actor (L = next player, P, R).
  static Map<String, Object?> _describe(
    GameSnapshot snapshot,
    int seat,
    PlayOptions options,
  ) {
    String name(int other) => const ['me', 'L', 'P', 'R'][(other - seat) % 4];
    final others = [for (var k = 1; k < 4; k++) (seat + k) % 4];
    final score = snapshot.scoreState;
    final wish = snapshot.deck.wish;
    return {
      'hand': _tokens(snapshot.hands[seat]),
      'trick': _tokens(snapshot.deck.turn.cards),
      'trick_type': snapshot.deck.turn.type.name,
      'trick_points': snapshot.trickPoints,
      'winner': switch (snapshot.trickWinner) {
        final int winner => name(winner),
        null => '-',
      },
      'counts': [for (final other in others) snapshot.hands[other].length],
      'hands': [for (final other in others) _tokens(snapshot.hands[other])],
      'calls': {
        for (final other in [seat, ...others])
          if (score.tichuCalls[other] != TichuCall.none)
            name(other): score.tichuCalls[other].name,
      },
      'out': [for (final other in score.finishOrder) name(other)],
      'wish': wish == CardFace.none ? '' : _rankToken(wish),
      'acts': [
        for (final turn in options.turns) _tokens(turn.cards),
        if (options.canPass) 'pass',
      ],
    };
  }

  static String _tokens(Iterable<Card> cards) {
    final sorted = [...cards]..sort((a, b) => _order(a) - _order(b));
    return sorted.map((c) => _rankToken(c.face)).join(' ');
  }

  static int _order(Card card) => switch (card.face) {
    CardFace.dog => -1,
    CardFace.mahJong => 1,
    CardFace.phoenix => 15,
    CardFace.dragon => 16,
    final face => faceRank(face),
  };

  static String _rankToken(CardFace face) => switch (face) {
    CardFace.dog => 'Dog',
    CardFace.mahJong => '1',
    CardFace.phoenix => 'Ph',
    CardFace.dragon => 'Dr',
    CardFace.ten => 'T',
    CardFace.none => '?',
    _ => rankLabel(face),
  };
}
