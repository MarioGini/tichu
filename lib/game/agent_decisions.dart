import 'dart:async';

import 'package:tichu/game/engine_state.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/player_agent.dart';

/// A decision the engine is waiting for from one player.
///
/// Shared by every driver of [PlayerAgent]s (the app's `AiTurnRunner`, the
/// headless training simulator, the playouts), so bots behave identically
/// in the app and in training. Drivers add their own concerns around it.
enum Decision {
  /// Acknowledge the cards received in the schupf.
  schupfReceipt,

  /// Call Grand Tichu or not (8 cards seen).
  grandTichu,

  /// Before anyone passes cards: call Tichu now, so the partner can react in
  /// the exchange? Only asked when the driver tracks these decisions.
  preSchupfTichu,

  /// Choose the three cards to pass.
  schupf,

  /// Give away the trick won with the Dragon.
  dragonGive,

  /// Play, pass or call Tichu.
  turn,
}

/// `decision` is up to the player at `seat`.
typedef DecisionRequest = ({Decision decision, int seat});

abstract final class AgentDecisions {
  /// The next pending decision among players accepted by [include] (all
  /// players when null), or null when none of them has to act.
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
    bool asks(int seat) => include == null || include(state.players[seat]);
    for (var seat = 0; seat < 4; seat++) {
      if (state.schupfUnread[seat] && asks(seat)) {
        return (decision: Decision.schupfReceipt, seat: seat);
      }
    }
    if (state.phase == GamePhase.schupf) {
      if (preSchupfDecided != null) {
        for (var seat = 0; seat < 4; seat++) {
          if (!preSchupfDecided.contains(seat) &&
              state.schupf[seat] == null &&
              state.canCallTichu(seat) &&
              asks(seat)) {
            return (decision: Decision.preSchupfTichu, seat: seat);
          }
        }
      }
      for (var seat = 0; seat < 4; seat++) {
        if (state.schupf[seat] == null && asks(seat)) {
          return (decision: Decision.schupf, seat: seat);
        }
      }
      return null;
    }
    final seat = state.pendingDragonGiveBy ?? state.currentSeat;
    if (!asks(seat)) return null;
    final decision = state.phase == GamePhase.grandTichu
        ? Decision.grandTichu
        : state.pendingDragonGiveBy == null
        ? Decision.turn
        : Decision.dragonGive;
    return (decision: decision, seat: seat);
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
