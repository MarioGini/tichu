part of 'headless.dart';

/// Asks the AIs for each pending decision, with exploration and schupf rows
/// for training data on top.
extension _Decisions on _HeadlessSimulator {
  Future<GameAction> _decide(
    GameEngineState state,
    GameSnapshot snapshot,
    List<AiPlayer> players,
  ) async {
    _explored = false;
    if (state.score.roundNumber != _preSchupfRound) {
      _preSchupfRound = state.score.roundNumber;
      _preSchupfDecided.clear();
    }
    while (true) {
      final request = AgentDecisions.next(
        state,
        preSchupfDecided: _preSchupfDecided,
      )!;
      final (:decision, :seat) = request;
      if (decision == Decision.preSchupfTichu) _preSchupfDecided.add(seat);
      if (decision == Decision.turn &&
          config.epsilon > 0 &&
          random.nextDouble() < config.epsilon) {
        _explored = true;
        return _randomPlay(snapshot, seat);
      }
      final action = await players[seat].decide(request, snapshot, state);
      if (action is SchupfAction) {
        return _exploreSchupf(state, snapshot, seat, action);
      }
      // Null: no Tichu before the schupf.
      if (action != null) return action;
    }
  }

  GameAction _randomPlay(GameSnapshot snapshot, int seat) {
    final options = PlayOptions.legal(snapshot, seat);
    final i = random.nextInt(options.count);
    final playerId = snapshot.players[seat].id;
    return i < options.turns.length
        ? PlayTurnAction(playerId: playerId, cards: options.turns[i].cards)
        : PassAction(playerId: playerId);
  }

  Future<SchupfAction> _exploreSchupf(
    GameEngineState state,
    GameSnapshot snapshot,
    int seat,
    SchupfAction chosen,
  ) async {
    final explored =
        config.schupfEpsilon > 0 && random.nextDouble() < config.schupfEpsilon;
    final action = explored
        ? _perturbSchupf(chosen, snapshot.hands[seat])
        : chosen;
    if (config.schupfRolloutRate == 0) {
      _bcWriter?.emitSchupf(snapshot, seat, action, explored: explored);
    } else if (random.nextDouble() < config.schupfRolloutRate) {
      final candidates = _schupfCandidates(snapshot.hands[seat].cards, action);
      _bcWriter?.emitSchupfLabels(
        snapshot,
        seat,
        candidates,
        await _schupfOutcomes(state, seat, candidates),
      );
    }
    return action;
  }

  /// Replace one to three (mostly one) of the passed cards with random other
  /// hand cards, and sometimes swap destinations.
  SchupfAction _perturbSchupf(SchupfAction base, Hand hand) {
    final chosen = [...base.cards];
    // Mostly small changes, so the data covers choices near the heuristic's.
    final roll = random.nextDouble();
    final changes = roll < 0.7 ? 1 : (roll < 0.95 ? 2 : 3);
    final slots = [0, 1, 2]..shuffle(random);
    for (final slot in slots.take(changes)) {
      // Stay within the bomb-safety convention for the opponents' cards.
      final pool = [
        for (final c in hand)
          if (!chosen.any((x) => sameCard(x, c)) &&
              (slot != 0 || SchupfFeatures.allowedLeft(c)) &&
              (slot != 2 || SchupfFeatures.allowedRight(c)))
            c,
      ];
      if (pool.isEmpty) break;
      chosen[slot] = pool[random.nextInt(pool.length)];
    }
    var swapped = chosen;
    if (random.nextBool()) {
      // Also explore who gets which card.
      final a = random.nextInt(3);
      final b = random.nextInt(3);
      final other = [...chosen];
      other[a] = chosen[b];
      other[b] = chosen[a];
      if (SchupfFeatures.allowedLeft(other[0]) &&
          SchupfFeatures.allowedRight(other[2])) {
        swapped = other;
      }
    }
    return _schupfOf(base.playerId, swapped);
  }

  static SchupfAction _schupfOf(String playerId, List<Card> cards) =>
      SchupfAction(
        playerId: playerId,
        toLeft: cards[0],
        toPartner: cards[1],
        toRight: cards[2],
      );
}
