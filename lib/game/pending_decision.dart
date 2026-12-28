import 'package:tichu/game/engine_state.dart';
import 'package:tichu/game/game_types.dart';

/// A decision the engine is waiting for from one player.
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

/// The next decision [state] waits for among the players accepted by
/// [include] (all when null), or null when none of them has to act.
DecisionRequest? pendingDecision(
  GameEngineState state, {
  bool Function(GamePlayer player)? include,
}) {
  bool asks(int seat) => include == null || include(state.players[seat]);
  for (var seat = 0; seat < 4; seat++) {
    if (state.schupfUnread[seat] && asks(seat)) {
      return (decision: Decision.schupfReceipt, seat: seat);
    }
  }
  if (state.phase == GamePhase.schupf) {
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
