import 'dart:async';

import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';

/// Contract for any player driver — AI or manual.
///
/// The backend calls [selectAction] during the play phase as the single
/// entry-point.  The default implementation checks whether a tichu call
/// is available before delegating to [selectTurn].  Subclasses may
/// override [selectAction] for custom orchestration.
abstract class PlayerAgent {
  int get seat;

  Future<bool> shouldCallGrandTichu(GameSnapshot snapshot);

  /// This and [selectTurn] / [selectAction] may answer at once: a search
  /// plays millions of turns with bots that never wait.
  FutureOr<bool> shouldCallTichu(GameSnapshot snapshot);

  /// Whether to call Tichu during the schupf phase, before passing cards.
  /// Defaults to no.
  Future<bool> shouldCallTichuBeforeSchupf(GameSnapshot snapshot) async =>
      false;

  Future<SchupfAction> selectSchupfCards(GameSnapshot snapshot);

  FutureOr<GameAction> selectTurn(GameSnapshot snapshot);

  /// Selects which opponent (seat index) receives the dragon trick.
  int selectDragonGive(GameSnapshot snapshot);

  /// Play-phase entry-point called by the backend.
  ///
  /// The default implementation evaluates a tichu call before delegating
  /// to [selectTurn].  Override for custom pre-turn logic.
  FutureOr<GameAction> selectAction(GameSnapshot snapshot) async {
    if (snapshot.canCallTichu(seat) && await shouldCallTichu(snapshot)) {
      return CallTichuAction(playerId: snapshot.players[seat].id);
    }
    return selectTurn(snapshot);
  }
}

/// Builds the agent of a seat for one game.
typedef AgentFactory = PlayerAgent Function(int seat);
