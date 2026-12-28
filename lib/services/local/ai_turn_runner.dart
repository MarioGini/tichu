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

/// Plays the bots of local games: asks each for the decisions the engine
/// waits for and applies them, turns only once they are confirmed.
class AiTurnRunner {
  AiTurnRunner({
    required this._engine,
    required this._agentFactory,
    this._belief,
    this._value,
    this._searchWorkers,
  });

  /// The engine of the games this runner plays bots in (the runtime's).
  final GameEngine _engine;
  final AgentFactory _agentFactory;
  final BeliefModel? _belief;

  /// Values the search's truncated rollouts (`AppBots.value`).
  final LeafEvaluator? _value;

  /// The workers that roll out the search's worlds with the same bots as
  /// [_agentFactory] (`AppBots.searchWorkers`), looked up at every search:
  /// they may get ready after the match started. Null (or returning null)
  /// = on this isolate.
  final RolloutWorkers? Function()? _searchWorkers;

  EndgameSearcher? _searcher;

  /// Endgame search of bots configured with one (see `AppBots`). Rollouts
  /// use fresh bots from the factory for every seat (humans included).
  /// Rebuilt when the workers change (once, when they get ready: its
  /// one-on-one solvers start over).
  EndgameSearcher get _endgameSearcher {
    final workers = _searchWorkers?.call();
    final searcher = _searcher;
    if (searcher != null && identical(searcher.workers, workers)) {
      return searcher;
    }
    return _searcher = EndgameSearcher(
      rolloutAgent: _agentFactory,
      yieldBetweenRollouts: true,
      belief: _belief,
      value: _value,
      workers: workers,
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
        return _endgameSearcher.refine(
          state: game.engineState,
          agent: agent,
          chosen: action!,
        );
      case Decision.dragonGive:
        return _endgameSearcher.refineDragonGift(
          state: game.engineState,
          agent: agent,
          chosen: action! as GiveDragonAction,
        );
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
