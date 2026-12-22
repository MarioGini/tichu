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
      final shouldCall = await agent.shouldCallTichuBeforeSchupf(snapshot);
      await _labelCall(state, snapshot, agent, 'pre', called: shouldCall);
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
    // schupf and plays, and logging of schupf decisions.
    switch (request) {
      case GrandTichuRequest(:final playerId):
        final shouldCall = await agent.shouldCallGrandTichu(snapshot);
        await _labelCall(state, snapshot, agent, 'grand', called: shouldCall);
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
        if (epsilon > 0 && random.nextDouble() < epsilon) {
          final randomAction = _pickRandomLegalAction(snapshot, playerId);
          if (randomAction != null) {
            _lastActionExplored = true;
            return randomAction;
          }
        }
        final action = await agent.selectAction(snapshot);
        // The bot decides on Tichu when it plays its first card; a pass
        // keeps the option (BotAgent.selectAction).
        if (action is! PassAction && canStillCallTichu(snapshot, playerId)) {
          await _labelCall(
            state,
            snapshot,
            agent,
            'tichu',
            called: action is CallTichuAction,
          );
        }
        return action;
      case GrandTichuRequest() ||
          DragonGiveRequest() ||
          SchupfReceiptRequest() ||
          PreSchupfTichuRequest():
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
}
