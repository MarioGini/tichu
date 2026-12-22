part of 'headless.dart';

/// Exploration for training data.
extension _Exploration on _HeadlessSimulator {
  /// Writes the call decision of [kind] by [agent] with its exact value
  /// (`--counterfactual-calls`), when it is to be labelled.
  Future<void> _labelCall(
    GameEngineState state,
    GameSnapshot snapshot,
    PlayerAgent agent,
    String kind, {
    required bool called,
  }) async {
    final writer = _bcWriter;
    if (writer == null || !_labelCounterfactual(kind, agent, snapshot)) return;
    final playerId = agent.playerId;
    final value = await _counterfactualCall(state, playerId, kind);
    if (value == null) return;
    writer.emitCallDecision(
      kind: kind,
      snapshot: snapshot,
      playerId: playerId,
      called: called,
      counterfactual: value,
      cfDetails: _lastCallDetails,
    );
  }

  /// Exact value of calling Tichu now for [playerId]'s team, in round
  /// points: the round is forked and played out twice with fresh,
  /// non-exploring agents — once with the call, once with the player never
  /// calling this round — and the team's point differences are subtracted.
  /// The deal is fixed and the bots are deterministic, so this label has no
  /// card-luck noise at all.
  ///
  /// [kind]: 'tichu' (play phase; the no-call branch never calls this
  /// round), 'grand' (Grand Tichu decision; no-call = declines, then plays
  /// on normally) or 'pre' (before the schupf; no-call = continues
  /// normally, may still call Tichu later).
  Future<double?> _counterfactualCall(
    GameEngineState state,
    String playerId,
    String kind,
  ) async {
    final team = state.players.firstWhere((p) => p.id == playerId).seat % 2;
    Future<(int, bool)?> playOut({
      required bool call,
      GameEngineState? base,
      BotAi? by,
    }) async {
      final fork = (base ?? state).copy();
      final forkAgents = {
        for (final p in fork.players)
          p.id: by == null ? agentFactory(p.id, p.seat) : by.bot.build(p.id),
      };
      final preDecided = {..._preSchupfDecided};
      if (kind == 'grand') {
        simulationEngine.applyAction(
          fork,
          GrandTichuDecisionAction(playerId: playerId, call: call),
        );
      } else if (call) {
        simulationEngine.applyAction(fork, CallTichuAction(playerId: playerId));
      }
      if (kind == 'pre') preDecided.add(playerId);
      for (var steps = 0; steps < 5000; steps++) {
        final score = fork.scoreTracker.state;
        if (score.roundComplete) {
          final diff = score.teamOneRound - score.teamTwoRound;
          final first =
              score.finishOrder.isNotEmpty &&
              score.finishOrder.first == playerId;
          return (team == 0 ? diff : -diff, first);
        }
        final request = AgentDecisions.next(
          simulationEngine,
          fork,
          preSchupfDecided: preDecided,
        );
        if (request == null) return null;
        if (request is PreSchupfTichuRequest) preDecided.add(request.playerId);
        final agent = forkAgents[request.playerId]!;
        final snap = simulationEngine.buildSnapshot(fork);
        // The decider keeps the counterfactual: no Tichu in the
        // no-call branch (selectTurn never calls).
        final chosen =
            kind == 'tichu' &&
                request is TurnRequest &&
                request.playerId == playerId
            ? await agent.selectTurn(snap)
            : await AgentDecisions.resolve(request, agent, snap, fork);
        if (chosen == null) continue;
        final search = by?.search;
        simulationEngine.applyAction(
          fork,
          search == null
              ? chosen
              : await search.refineRequest(
                  request,
                  state: fork,
                  agent: agent,
                  chosen: chosen,
                ),
        );
      }
      return null;
    }

    _lastCallDetails = null;
    final withCall = await playOut(call: true);
    final without = await playOut(call: false);
    if (withCall == null || without == null) return null;
    // Ground truth of both branches for success / strength models: round
    // points (own team) and whether this player went out first.
    _lastCallDetails = {
      'call_points': withCall.$1,
      'call_first': withCall.$2,
      'nocall_points': without.$1,
      'nocall_first': without.$2,
    };
    // The same two branches played by the searching bot (--call-label-ai).
    if (callLabelAi case final BotAi ai) {
      final searchedCall = await playOut(call: true, by: ai);
      final searchedNone = await playOut(call: false, by: ai);
      if (searchedCall != null && searchedNone != null) {
        _lastCallDetails!['search_cf'] = searchedCall.$1 - searchedNone.$1;
        _lastCallDetails!['search_call_first'] = searchedCall.$2;
      }
    }
    final searcher = callSearcher;
    if (kind == 'grand' && pimcWorlds > 0 && searcher != null) {
      _lastCallDetails!['call_advantages'] = await searcher.grandAdvantages(
        state: state,
        playerId: playerId,
        worlds: pimcWorlds,
      );
    }
    if (kind == 'tichu' && pimcWorlds > 0 && searcher != null) {
      // Decision-time simulation as the bots do it (EndgameSearch.callWorlds).
      final agent = agentFactory(
        playerId,
        state.players.firstWhere((p) => p.id == playerId).seat,
      );
      _lastCallDetails!['call_advantages'] = await searcher.callAdvantages(
        state: state,
        playerId: playerId,
        config: ShippedBots.search.copyWith(callWorlds: pimcWorlds),
        play: await agent.selectTurn(simulationEngine.buildSnapshot(state)),
      );
    }
    return (withCall.$1 - without.$1).toDouble();
  }

  /// Replace one to three (mostly one) of the passed cards with random other
  /// hand cards, and sometimes swap destinations.
  SchupfAction _perturbSchupf(SchupfAction base, List<Card> hand) {
    final chosen = [base.toLeft, base.toPartner, base.toRight];
    // Mostly small changes, so the data covers choices near the heuristic's.
    final roll = random.nextDouble();
    final changes = roll < 0.7 ? 1 : (roll < 0.95 ? 2 : 3);
    final slots = [0, 1, 2]..shuffle(random);
    for (final slot in slots.take(changes)) {
      // Stay within the bomb-safety convention for the opponents' cards.
      final pool = [
        for (final c in hand)
          if (!chosen.any((x) => _sameCard(x, c)) &&
              (slot != 0 || SchupfFeatures.allowedLeft(c)) &&
              (slot != 2 || SchupfFeatures.allowedRight(c)))
            c,
      ];
      if (pool.isEmpty) break;
      chosen[slot] = pool[random.nextInt(pool.length)];
    }
    if (random.nextBool()) {
      // Also explore who gets which card.
      final a = random.nextInt(3);
      final b = random.nextInt(3);
      final swapped = [...chosen];
      swapped[a] = chosen[b];
      swapped[b] = chosen[a];
      if (SchupfFeatures.allowedLeft(swapped[0]) &&
          SchupfFeatures.allowedRight(swapped[2])) {
        chosen
          ..clear()
          ..addAll(swapped);
      }
    }
    return SchupfAction(
      playerId: base.playerId,
      toLeft: chosen[0],
      toPartner: chosen[1],
      toRight: chosen[2],
    );
  }

  bool _sameCard(Card a, Card b) => a.face == b.face && a.color == b.color;

  GameAction? _pickRandomLegalAction(GameSnapshot snapshot, String playerId) {
    final hand = List<Card>.from(snapshot.hands[playerId] ?? const <Card>[]);
    if (hand.isEmpty) return null;

    final legalTurns = generateLegalTurns(snapshot.deck, List<Card>.from(hand));

    // Honour any active wish: if the wish must be fulfilled and this turn
    // doesn't fulfil it, skip it. mahJong() returns true when the wish is
    // active and the turn fails to satisfy it.
    final wishFiltered = <TichuTurn>[
      for (final turn in legalTurns)
        if (!mahJong(snapshot.deck, turn, hand)) turn,
    ];

    // Pass legality also requires non-empty deck and that the wish (if any)
    // does not need to be fulfilled by this player on this turn.
    final canPass =
        snapshot.deck.turn.type != TurnType.empty &&
        snapshot.deck.turn.type != TurnType.none &&
        !mahJong(snapshot.deck, TichuTurn(TurnType.none, const []), hand);

    final actions = <GameAction>[
      for (final turn in wishFiltered)
        PlayTurnAction(playerId: playerId, cards: List<Card>.from(turn.cards)),
      if (canPass) PassAction(playerId: playerId),
    ];

    if (actions.isEmpty) return null;
    return actions[random.nextInt(actions.length)];
  }
}
