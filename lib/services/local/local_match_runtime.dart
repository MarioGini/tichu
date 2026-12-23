import 'dart:async';
import 'dart:math';

import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_exceptions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/player_agent.dart';
import 'package:tichu/game/record/game_record.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';
import 'package:tichu/services/local/ai_turn_runner.dart';
import 'package:tichu/services/local/local_game_state.dart';
import 'package:tichu/services/request_rejected_exception.dart';

/// Fully local, in-process runtime for a single match.
///
/// This owns engine state and AI orchestration but does not expose any UI-
/// facing transport contract. Higher-level services adapt it into the
/// session/match APIs.
class LocalMatchRuntime {
  final GameEngine _engine;
  final AiTurnRunner _aiRunner;
  final Map<String, LocalGameState> _games = {};

  /// Bots come from [agentFactory], anew every round (the app plays with
  /// its loaded bots: `AppBots.matchRuntime`). [belief], [value] and [searchWorkers] serve
  /// their endgame search.
  LocalMatchRuntime({
    GameEngine? engine,
    Random? random,
    required AgentFactory agentFactory,
    BeliefModel? belief,
    LeafEvaluator? value,
    RolloutWorkers? Function()? searchWorkers,
    Map<String, PlayerAgent>? automatedAgents,
  }) : this._(
         engine ?? GameEngineImpl(random: random),
         agentFactory,
         belief,
         value,
         searchWorkers,
         automatedAgents,
       );

  LocalMatchRuntime._(
    this._engine,
    AgentFactory agentFactory,
    BeliefModel? belief,
    LeafEvaluator? value,
    RolloutWorkers? Function()? searchWorkers,
    Map<String, PlayerAgent>? automatedAgents,
  ) : _aiRunner = AiTurnRunner(
        engine: _engine,
        agentFactory: agentFactory,
        belief: belief,
        value: value,
        searchWorkers: searchWorkers,
      ) {
    if (automatedAgents != null) {
      _aiRunner.addAgents(automatedAgents);
    }
  }

  Future<void> setAutomatedActionDelay(Duration delay) async {
    _aiRunner.automatedActionDelay = delay;
  }

  Stream<GameSnapshot> watchGameState(String gameId) =>
      _requireGame(gameId).watchSnapshots();

  Future<String> createGame(
    List<GamePlayer> players, {
    int targetScore = 1000,
  }) async {
    // A UUID, so a stored game record can be looked up by the match id.
    final gameId = generateUuidV4();
    final engineState = _engine.createGame(
      gameId: gameId,
      players: players,
      targetScore: targetScore,
    );
    final state = LocalGameState(engineState: engineState);
    _aiRunner.ensureAgents(players);
    _games[gameId] = state;
    _emitSnapshot(state);
    return gameId;
  }

  Future<void> startNewRound(String gameId) async {
    final state = _requireGame(gameId);
    _engine.startNewRound(state.engineState);
    _aiRunner.renewAgents(state.engineState.players);
    _clearPendingOpponentTurn(state);
    _emitSnapshot(state);
    await _runAi(state);
  }

  Future<void> startGame(String gameId) async {
    final state = _requireGame(gameId);
    _engine.startGame(state.engineState);
    _aiRunner.renewAgents(state.engineState.players);
    _clearPendingOpponentTurn(state);
    _emitSnapshot(state);
    await _runAi(state);
  }

  Future<void> submitAction(String gameId, GameAction action) async {
    final state = _requireGame(gameId);

    if (state.opponentAwaitingConfirmation &&
        action is! ConfirmOpponentTurnAction &&
        action is! AcknowledgeSchupfAction &&
        action is! CallTichuAction) {
      throw const IllegalActionException(
        'Confirm the pending opponent turn before continuing.',
      );
    }

    if (action is ConfirmOpponentTurnAction) {
      if (!state.opponentAwaitingConfirmation ||
          state.pendingOpponentAction == null) {
        return;
      }
      final pendingAction = state.pendingOpponentAction!;
      _clearPendingOpponentTurn(state);
      _engine.applyAction(state.engineState, pendingAction);
      _emitSnapshot(state);
      await _runAi(state);
      return;
    }

    _engine.applyAction(state.engineState, action);

    if (action is PlayTurnAction || action is PassAction) {
      state.opponentAwaitingConfirmation =
          state.engineState.pendingDragonGiveBy == null &&
          _engine.shouldPauseForAutomatedOpponent(
            state.engineState,
            action.playerId,
          );
    }

    _emitSnapshot(state);
    await _runAi(state);
  }

  /// Hands [playerId]'s seat to a bot ([PlayerType.automated]) or back.
  Future<void> setPlayerType(
    String gameId,
    String playerId,
    PlayerType type,
  ) async {
    final state = _requireGame(gameId);
    final players = state.engineState.players;
    final index = players.indexWhere((p) => p.id == playerId);
    final player = players[index];
    if (player.type == type) return;
    players[index] = GamePlayer(
      id: player.id,
      name: player.name,
      seat: player.seat,
      type: type,
    );
    // The returning human plays the move the bot had staged for them.
    if (type == PlayerType.human && state.pendingOpponentPlayerId == playerId) {
      _clearPendingOpponentTurn(state);
    }
    _aiRunner.ensureAgents(players);
    _emitSnapshot(state);
    await _runAi(state);
  }

  Future<void> disposeGame(String gameId) async {
    final state = _games.remove(gameId);
    await state?.controller.close();
  }

  LocalGameState _requireGame(String gameId) {
    final state = _games[gameId];
    if (state == null) {
      throw RequestRejectedException('Unknown gameId: $gameId');
    }
    return state;
  }

  void _emitSnapshot(LocalGameState state) {
    // A bot still thinking when its game is disposed publishes nothing.
    if (state.controller.isClosed) return;
    final snapshot = _buildSnapshot(state);
    state.latestSnapshot = snapshot;
    state.controller.add(snapshot);
  }

  GameSnapshot _buildSnapshot(LocalGameState state) => _engine.buildSnapshot(
    state.engineState,
    pendingOpponentPlayerId: state.pendingOpponentPlayerId,
    pendingOpponentCards: state.pendingOpponentCards,
    pendingOpponentPass: state.pendingOpponentPass,
    opponentAwaitingConfirmation: state.opponentAwaitingConfirmation,
  );

  /// One bot run per game at a time: a request during a run makes it loop
  /// once more (two parallel runs would both answer the same decision).
  Future<void> _runAi(LocalGameState state) {
    final active = state.aiRun;
    if (active != null) {
      state.aiRerun = true;
      return active;
    }
    return state.aiRun = _runAiLoop(state);
  }

  Future<void> _runAiLoop(LocalGameState state) async {
    try {
      do {
        state.aiRerun = false;
        await _aiRunner.runAutomatedPlayers(
          state,
          buildSnapshot: () => _buildSnapshot(state),
          emitSnapshot: () => _emitSnapshot(state),
        );
      } while (state.aiRerun);
    } finally {
      // Same synchronous step as the last rerun check: no request is lost.
      state.aiRun = null;
    }
  }

  void _clearPendingOpponentTurn(LocalGameState state) {
    state.pendingOpponentAction = null;
    state.pendingOpponentPlayerId = null;
    state.pendingOpponentCards.clear();
    state.pendingOpponentPass = false;
    state.opponentAwaitingConfirmation = false;
  }
}
