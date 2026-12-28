import 'dart:async';

import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/agents/player_agent.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_exceptions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/record/game_record.dart';
import 'package:tichu/services/local/ai_turn_runner.dart';
import 'package:tichu/services/local/local_game_state.dart';
import 'package:tichu/services/request_rejected_exception.dart';

/// Fully local, in-process runtime for a match.
///
/// This owns engine state and AI orchestration but does not expose any UI-
/// facing transport contract. Higher-level services adapt it into the
/// session/match APIs.
class LocalMatchRuntime {
  /// Bots come from [agentFactory], anew every round (the app plays with
  /// its loaded bots: `AppBots.matchRuntime`). [belief], [value] and
  /// [searchWorkers] serve their endgame search.
  LocalMatchRuntime({
    GameEngine? engine,
    required AgentFactory agentFactory,
    BeliefModel? belief,
    LeafEvaluator? value,
    RolloutWorkers? Function()? searchWorkers,
  }) : this._(
         engine ?? GameEngine(),
         agentFactory,
         belief,
         value,
         searchWorkers,
       );

  LocalMatchRuntime._(
    this._engine,
    AgentFactory agentFactory,
    BeliefModel? belief,
    LeafEvaluator? value,
    RolloutWorkers? Function()? searchWorkers,
  ) : _aiRunner = AiTurnRunner(
        engine: _engine,
        agentFactory: agentFactory,
        belief: belief,
        value: value,
        searchWorkers: searchWorkers,
      );

  final GameEngine _engine;
  final AiTurnRunner _aiRunner;
  final Map<String, LocalGameState> _games = {};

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
    _games[gameId] = LocalGameState(
      _engine.createGame(
        gameId: gameId,
        players: players,
        targetScore: targetScore,
      ),
    )..emitSnapshot();
    return gameId;
  }

  /// Lets the bots of a created game play.
  Future<void> startGame(String gameId) => _runAi(_requireGame(gameId));

  Future<void> startNewRound(String gameId) async {
    final game = _requireGame(gameId);
    _engine.startNewRound(game.engineState);
    // New bots, so that the round is played as the player's options say now
    // (the schupf rule).
    game.agents.fillRange(0, 4, null);
    game
      ..preSchupfDecided.clear()
      ..pending = null
      ..emitSnapshot();
    await _runAi(game);
  }

  Future<void> submitAction(String gameId, GameAction action) async {
    final game = _requireGame(gameId);
    if (action is ConfirmOpponentTurnAction) {
      final pending = game.pending;
      if (pending == null || !pending.awaitsConfirmation) return;
      game.pending = null;
      _engine.applyAction(game.engineState, pending.action);
    } else {
      if (game.awaitsConfirmation &&
          action is! AcknowledgeSchupfAction &&
          action is! CallTichuAction) {
        throw const IllegalActionException(
          'Confirm the pending opponent turn before continuing.',
        );
      }
      _engine.applyAction(game.engineState, action);
    }
    game.emitSnapshot();
    await _runAi(game);
  }

  /// Hands [playerId]'s seat to a bot ([PlayerType.automated]) or back.
  Future<void> setPlayerType(
    String gameId,
    String playerId,
    PlayerType type,
  ) async {
    final game = _requireGame(gameId);
    final players = game.engineState.players;
    final seat = game.engineState.seatOf(playerId);
    final player = players[seat];
    if (player.type == type) return;
    players[seat] = GamePlayer(
      id: player.id,
      name: player.name,
      seat: seat,
      type: type,
    );
    // The returning human plays the move the bot had staged for them.
    if (type == PlayerType.human && game.pending?.seat == seat) {
      game.pending = null;
    }
    game.emitSnapshot();
    await _runAi(game);
  }

  Future<void> disposeGame(String gameId) async =>
      _games.remove(gameId)?.close();

  LocalGameState _requireGame(String gameId) =>
      _games[gameId] ??
      (throw RequestRejectedException('Unknown gameId: $gameId'));

  /// One bot run per game at a time: a request during a run makes it loop
  /// once more (two parallel runs would both answer the same decision).
  Future<void> _runAi(LocalGameState game) {
    if (game.aiRun case final active?) {
      game.aiRerun = true;
      return active;
    }
    return game.aiRun = _runAiLoop(game);
  }

  Future<void> _runAiLoop(LocalGameState game) async {
    try {
      do {
        game.aiRerun = false;
        await _aiRunner.run(game);
      } while (game.aiRerun);
    } finally {
      // Same synchronous step as the last rerun check: no request is lost.
      game.aiRun = null;
    }
  }
}
