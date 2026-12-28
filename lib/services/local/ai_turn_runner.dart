import 'dart:async';

import 'package:tichu/agents/agent_decisions.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/agents/player_agent.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/services/local/local_game_state.dart';

/// What the bots' search runs with: the card-location model (null: uniform
/// worlds), the value net of its truncated rollouts, and the workers that
/// roll out its worlds with the same bots as the runner's factory (null: on
/// this isolate).
typedef SearchResources = ({
  BeliefModel? belief,
  LeafEvaluator? value,
  RolloutWorkers? workers,
});

/// Plays the bots of local games: asks each for the decisions the engine
/// waits for and applies them, turns only once they are confirmed.
class AiTurnRunner {
  AiTurnRunner({
    required this._engine,
    required this._agentFactory,
    this._search = _plainSearch,
  });

  static SearchResources? _plainSearch() =>
      (belief: null, value: null, workers: null);

  /// The engine of the games this runner plays bots in (the runtime's).
  final GameEngine _engine;
  final AgentFactory _agentFactory;

  /// Looked up at every move, as its parts may get ready after the match
  /// started (`AppBots.search`). While it returns null the bots play their
  /// policy's moves as they are.
  final SearchResources? Function() _search;

  SearchResources? _searcherResources;
  EndgameSearcher? _searcher;

  /// Endgame search of bots configured with one (see `AppBots`). Rollouts
  /// use fresh bots from the factory for every seat (humans included).
  /// Rebuilt when its resources change (when they get ready: its
  /// one-on-one solvers start over); null while there are none.
  EndgameSearcher? get _endgameSearcher {
    final resources = _search();
    if (resources == null) return null;
    if (_searcher case final searcher? when resources == _searcherResources) {
      return searcher;
    }
    _searcherResources = resources;
    return _searcher = EndgameSearcher(
      rolloutAgent: _agentFactory,
      yieldBetweenRollouts: true,
      belief: resources.belief,
      value: resources.value,
      workers: resources.workers,
    );
  }

  Duration automatedActionDelay = const Duration(seconds: 1);

  /// Runs the bots of [game] until a person is to act or a bot's turn waits
  /// to be confirmed.
  Future<void> run(LocalGameState game) async {
    while (!game.awaitsConfirmation) {
      final request = _next(game);
      if (request == null) return;
      final moves = game.engineState.roundLog.length;
      final action = await _answer(game, request);
      // People act while a bot thinks or waits: they may bomb, or take
      // their seat back. Then the engine waits for something else.
      if (_next(game) != request || game.engineState.roundLog.length != moves) {
        continue;
      }
      if (request.decision == Decision.preSchupfTichu) {
        game.preSchupfDecided.add(request.seat);
      }
      if (action == null) continue;
      if (request.decision == Decision.turn) {
        game.pending = (
          seat: request.seat,
          action: action,
          awaitsConfirmation: true,
        );
      } else {
        _engine.applyAction(game.engineState, action);
      }
      game.emitSnapshot();
    }
  }

  /// The decision the engine waits for from a bot, null when there is none.
  DecisionRequest? _next(LocalGameState game) {
    final state = game.engineState;
    if (state.score.roundComplete) return null;
    final request = AgentDecisions.next(
      state,
      include: (player) => player.type == PlayerType.automated,
      preSchupfDecided: game.preSchupfDecided,
    );
    // Play starts once the people have seen the cards passed to them.
    return state.awaitsPerson && request?.decision != Decision.schupfReceipt
        ? null
        : request;
  }

  Future<GameAction?> _answer(
    LocalGameState game,
    DecisionRequest request,
  ) async {
    final seat = request.seat;
    final agent = game.agents[seat] ??= _agentFactory(seat);
    final action = await AgentDecisions.resolve(
      request,
      agent,
      game.snapshot(),
    );
    switch (request.decision) {
      case Decision.schupfReceipt:
        await _delay();
      case Decision.schupf:
        game
          ..pending = (seat: seat, action: action!, awaitsConfirmation: false)
          ..emitSnapshot();
        await _delay();
        game.pending = null;
      case Decision.turn:
        return await _endgameSearcher?.refine(
              state: game.engineState,
              agent: agent,
              chosen: action!,
            ) ??
            action;
      case Decision.dragonGive:
        return await _endgameSearcher?.refineDragonGift(
              state: game.engineState,
              agent: agent,
              chosen: action! as GiveDragonAction,
            ) ??
            action;
      case Decision.grandTichu || Decision.preSchupfTichu:
    }
    return action;
  }

  Future<void> _delay() async {
    if (automatedActionDelay > Duration.zero) {
      await Future<void>.delayed(automatedActionDelay);
    }
  }
}
