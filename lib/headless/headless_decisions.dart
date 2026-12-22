part of 'headless.dart';

/// Asks the bots for each pending decision, with exploration on top.
extension _Decisions on _HeadlessSimulator {
  Future<GameAction?> _selectAction({
    required GameEngine engine,
    required GameEngineState state,
    required GameSnapshot snapshot,
    required Map<String, PlayerAgent> agents,
    required Map<String, AiPlayer>? ais,
  }) async {
    _lastActionExplored = false;
    final round = state.scoreTracker.state.roundNumber;
    if (round != _preSchupfRound) {
      _preSchupfRound = round;
      _preSchupfDecided.clear();
    }
    if (ais != null) return _aiDecision(engine, state, snapshot, ais);
    var request = AgentDecisions.next(
      engine,
      state,
      preSchupfDecided: _preSchupfDecided,
    );
    // Pre-schupf Tichu: every player decides before anyone passes.
    while (request is PreSchupfTichuRequest) {
      final playerId = request.playerId;
      _preSchupfDecided.add(playerId);
      final agent = agents[playerId];
      if (agent == null) {
        throw StateError('No agent registered for $playerId.');
      }
      var shouldCall = await agent.shouldCallTichuBeforeSchupf(snapshot);
      final explored = callEpsilon > 0 && random.nextDouble() < callEpsilon;
      if (explored) shouldCall = !shouldCall;
      _bcWriter?.emitCallDecision(
        kind: 'pre',
        snapshot: snapshot,
        playerId: playerId,
        called: shouldCall,
        explored: explored,
        counterfactual: _labelCounterfactual('pre', agent, snapshot)
            ? await _counterfactualCall(state, playerId, 'pre')
            : null,
        cfDetails: _lastCallDetails,
      );
      if (shouldCall) return CallTichuAction(playerId: playerId);
      request = AgentDecisions.next(
        engine,
        state,
        preSchupfDecided: _preSchupfDecided,
      );
    }
    if (request == null) {
      throw StateError('No pending decision in phase ${state.phase}.');
    }
    final agent = agents[request.playerId];
    if (agent == null) {
      throw StateError('No agent registered for ${request.playerId}.');
    }

    // Training-only hooks around the shared decision logic: exploration of
    // calls / schupf / plays, and logging of call and schupf decisions.
    switch (request) {
      case GrandTichuRequest(:final playerId):
        var shouldCall = await agent.shouldCallGrandTichu(snapshot);
        final explored = callEpsilon > 0 && random.nextDouble() < callEpsilon;
        if (explored) shouldCall = !shouldCall;
        _bcWriter?.emitCallDecision(
          kind: 'grand',
          snapshot: snapshot,
          playerId: playerId,
          called: shouldCall,
          explored: explored,
          counterfactual: _labelCounterfactual('grand', agent, snapshot)
              ? await _counterfactualCall(state, playerId, 'grand')
              : null,
          cfDetails: _lastCallDetails,
        );
        return GrandTichuDecisionAction(playerId: playerId, call: shouldCall);
      case SchupfRequest(:final playerId):
        var selection = await agent.selectSchupfCards(snapshot);
        final explored =
            schupfEpsilon > 0 && random.nextDouble() < schupfEpsilon;
        if (explored) {
          selection = _perturbSchupf(
            selection,
            snapshot.hands[playerId] ?? const <Card>[],
          );
        }
        if (schupfRolloutRate > 0) {
          if (random.nextDouble() < schupfRolloutRate) {
            await _labelSchupf(
              state: state,
              snapshot: snapshot,
              playerId: playerId,
              chosen: selection,
            );
          }
        } else {
          _bcWriter?.emitSchupfDecision(
            snapshot: snapshot,
            action: selection,
            explored: explored,
          );
        }
        return selection;
      case TurnRequest(:final playerId):
        final turn = await _selectTurn(
          engine: engine,
          state: state,
          snapshot: snapshot,
          playerId: playerId,
          agent: agent,
        );
        final searcher = searches[_seatOf(state, playerId)];
        if (turn == null || searcher == null || _lastActionExplored) {
          return turn;
        }
        return searcher.refine(state: state, agent: agent, chosen: turn);
      case DragonGiveRequest(:final playerId):
        final gift = await AgentDecisions.resolve(
          request,
          agent,
          snapshot,
          state,
        );
        final searcher = searches[_seatOf(state, playerId)];
        if (gift is! GiveDragonAction || searcher == null) return gift;
        return searcher.refineDragonGift(
          state: state,
          agent: agent,
          chosen: gift,
        );
      case SchupfReceiptRequest() || PreSchupfTichuRequest():
        return AgentDecisions.resolve(request, agent, snapshot, state);
    }
  }

  /// Whole AIs (`--ai`): every decision, pre-schupf Tichu included, is the
  /// seat's AI's, without exploration or labels.
  Future<GameAction?> _aiDecision(
    GameEngine engine,
    GameEngineState state,
    GameSnapshot snapshot,
    Map<String, AiPlayer> ais,
  ) async {
    var request = AgentDecisions.next(
      engine,
      state,
      preSchupfDecided: _preSchupfDecided,
    );
    while (request is PreSchupfTichuRequest) {
      _preSchupfDecided.add(request.playerId);
      final call = await ais[request.playerId]!.decide(
        request,
        snapshot,
        state,
      );
      if (call != null) return call;
      request = AgentDecisions.next(
        engine,
        state,
        preSchupfDecided: _preSchupfDecided,
      );
    }
    if (request == null) {
      throw StateError('No pending decision in phase ${state.phase}.');
    }
    return ais[request.playerId]!.decide(request, snapshot, state);
  }

  int _seatOf(GameEngineState state, String playerId) =>
      state.players.firstWhere((p) => p.id == playerId).seat;

  Future<GameAction?> _selectTurn({
    required GameEngine engine,
    required GameEngineState state,
    required GameSnapshot snapshot,
    required String playerId,
    required PlayerAgent agent,
  }) async {
    if (epsilon > 0 && random.nextDouble() < epsilon) {
      final randomAction = _pickRandomLegalAction(snapshot, playerId);
      if (randomAction != null) {
        _lastActionExplored = true;
        return randomAction;
      }
    }

    final tichuKey = '${snapshot.scoreState.roundNumber}:$playerId';
    final canCall =
        (snapshot.canCallTichuByPlayer[playerId] ?? false) &&
        (snapshot.scoreState.tichuCalls[playerId] ?? TichuCall.none) ==
            TichuCall.none &&
        !_tichuDecided.contains(tichuKey);
    // The bot decides when it plays its first card; a pass keeps the
    // option (see SmartAiAgent.selectAction).
    GameAction? turn;
    if (canCall && agent is SmartAiAgent) {
      turn = await agent.selectTurn(snapshot);
      if (turn is PassAction) return turn;
    }
    if (canCall && _tichuDecided.add(tichuKey)) {
      // The Tichu decision of this round: explore + log it.
      var shouldCall = await agent.shouldCallTichu(snapshot);
      final explored = callEpsilon > 0 && random.nextDouble() < callEpsilon;
      if (explored) shouldCall = !shouldCall;
      _bcWriter?.emitCallDecision(
        kind: 'tichu',
        snapshot: snapshot,
        playerId: playerId,
        called: shouldCall,
        explored: explored,
        counterfactual: _labelCounterfactual('tichu', agent, snapshot)
            ? await _counterfactualCall(state, playerId, 'tichu')
            : null,
        cfDetails: _lastCallDetails,
      );
      if (shouldCall) return CallTichuAction(playerId: playerId);
      return turn ?? await agent.selectTurn(snapshot);
    }
    return await agent.selectAction(snapshot);
  }
}
