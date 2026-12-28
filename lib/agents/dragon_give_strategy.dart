import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/scoring/score_state.dart';

abstract interface class DragonGiveStrategy {
  int selectDragonGive(GameSnapshot snapshot, int seat);
}

class DefaultDragonGiveStrategy implements DragonGiveStrategy {
  const DefaultDragonGiveStrategy();

  @override
  int selectDragonGive(GameSnapshot snapshot, int seat) {
    final leftSeat = (seat + 1) % 4;
    final rightSeat = (seat + 3) % 4;
    final tichuCalls = snapshot.scoreState.tichuCalls;
    final leftCall = tichuCalls[leftSeat];
    final rightCall = tichuCalls[rightSeat];

    if (leftCall != TichuCall.none && rightCall == TichuCall.none) {
      return rightSeat;
    }
    if (rightCall != TichuCall.none && leftCall == TichuCall.none) {
      return leftSeat;
    }

    final leftCards = snapshot.hands[leftSeat].length;
    final rightCards = snapshot.hands[rightSeat].length;

    // The right one on a tie: better in playouts (rl/FINDINGS.md).
    return leftCards > rightCards ? leftSeat : rightSeat;
  }
}
