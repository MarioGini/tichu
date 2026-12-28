import 'dart:async';

import 'package:tichu/agents/player_agent.dart';
import 'package:tichu/game/engine_state.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/pending_decision.dart';

export 'package:tichu/game/pending_decision.dart';

/// Asks [PlayerAgent]s for the decisions a game waits for.
///
/// Shared by every driver of agents (the app's `AiTurnRunner`, the headless
/// training simulator, the playouts), so bots behave identically in the app
/// and in training. Drivers add their own concerns around it.
abstract final class AgentDecisions {
  /// The next [pendingDecision] among players accepted by [include].
  ///
  /// When [preSchupfDecided] is given, every seat not in it (and without a
  /// call yet) is first asked for a [Decision.preSchupfTichu] in the schupf
  /// phase; the driver adds the seat to the set once asked.
  ///
  /// Bots are never offered an out-of-turn bomb (measured: about -50 points
  /// per bomb); only humans in the app bomb out of turn.
  static DecisionRequest? next(
    GameEngineState state, {
    bool Function(GamePlayer player)? include,
    Set<int>? preSchupfDecided,
  }) {
    final request = pendingDecision(state, include: include);
    if (preSchupfDecided == null || request?.decision != Decision.schupf) {
      return request;
    }
    for (final GamePlayer(:seat) in state.players) {
      if (!preSchupfDecided.contains(seat) &&
          state.schupf[seat] == null &&
          state.canCallTichu(seat) &&
          (include == null || include(state.players[seat]))) {
        return (decision: Decision.preSchupfTichu, seat: seat);
      }
    }
    return request;
  }

  /// Ask [agent] for its answer to [request] and return it as an action.
  /// Returns null only for a [Decision.preSchupfTichu] answered with "no".
  ///
  /// A turn is answered at once when the agent does (bots): the playouts of
  /// a search then run without a future per move.
  static FutureOr<GameAction?> resolve(
    DecisionRequest request,
    PlayerAgent agent,
    GameSnapshot snapshot,
  ) => request.decision == Decision.turn
      ? agent.selectAction(snapshot)
      : _resolveOther(request, agent, snapshot);

  static Future<GameAction?> _resolveOther(
    DecisionRequest request,
    PlayerAgent agent,
    GameSnapshot snapshot,
  ) async {
    final playerId = snapshot.players[request.seat].id;
    return switch (request.decision) {
      Decision.schupfReceipt => AcknowledgeSchupfAction(playerId: playerId),
      Decision.grandTichu => GrandTichuDecisionAction(
        playerId: playerId,
        call: await agent.shouldCallGrandTichu(snapshot),
      ),
      Decision.preSchupfTichu =>
        await agent.shouldCallTichuBeforeSchupf(snapshot)
            ? CallTichuAction(playerId: playerId)
            : null,
      Decision.schupf => await agent.selectSchupfCards(snapshot),
      Decision.dragonGive => GiveDragonAction(
        playerId: playerId,
        targetPlayerId: snapshot.players[agent.selectDragonGive(snapshot)].id,
      ),
      Decision.turn => await agent.selectAction(snapshot),
    };
  }
}
