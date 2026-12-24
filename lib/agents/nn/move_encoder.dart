import 'dart:math';

import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// The latest moves of a round the belief transformer reads (a round has
/// about 60; older ones are left out).
const int moveLimit = 128;

/// Fields of a move, each a class index below its [moveFieldSizes]:
/// 0. who moved: 0 the decider, 1 left, 2 partner, 3 right,
/// 1. the trick on the table ([TurnType.index]),
/// 2. its value, rounded down (at most 26),
/// 3. its number of cards (0: led),
/// 4. who was winning it, as in field 0 (4: led),
/// 5. the wished rank to honour (2..14, 0 none),
/// 6. the mover's cards left after the move.
const int moveFieldCount = 7;
const List<int> moveFieldSizes = [4, 10, 27, 15, 5, 15, 15];

/// A round's plays and passes in order, as one player saw them, and the cards
/// that player knows to be in another hand.
class MoveSequence {
  /// Per move its [moveFieldCount] fields.
  final List<List<int>> moves;

  /// Per card slot the index in [moves] of the move that played it, -1 for
  /// none of them; [heldBy] of the player who holds it if the decider passed
  /// it to them in the schupf.
  final List<int> playedAt;

  /// The [playedAt] of a card passed to [holder] (0 left, 1 partner, 2 right).
  static int heldBy(int holder) => -2 - holder;

  const MoveSequence(this.moves, this.playedAt);
}

/// The last [moveLimit] moves of [snapshot]'s round as [playerId] saw them.
MoveSequence encodeMoves(GameSnapshot snapshot, String playerId) {
  final mySeat = snapshot.players.firstWhere((p) => p.id == playerId).seat;
  final seats = {for (final p in snapshot.players) p.id: (p.seat - mySeat) % 4};
  final log = snapshot.roundLog;
  final skipped = max(0, log.length - moveLimit);
  final moves = <List<int>>[];
  final playedAt = List<int>.filled(CardKnowledge.slotCount, -1);
  final left = List<int>.filled(4, 14);
  var trickCards = 0;
  for (final (i, e) in log.indexed) {
    final seat = seats[e.playerId]!;
    left[seat] -= e.cards.length;
    final led = e.trickWinner.isEmpty;
    if (i >= skipped) {
      for (final card in e.cards) {
        playedAt[cardSlot(card)] = i - skipped;
      }
      moves.add([
        seat,
        if (led) 0 else e.trickType.index,
        if (led) 0 else min(26, e.trickValue.floor()),
        if (led) 0 else trickCards,
        if (led) 4 else seats[e.trickWinner]!,
        faceRank(e.wish),
        left[seat],
      ]);
    }
    if (!e.isPass) trickCards = e.cards.length;
  }
  final pass = snapshot.schupfSelections[playerId];
  if (snapshot.phase == GamePhase.play && pass != null) {
    final known = CardKnowledge.of(snapshot, playerId);
    for (final (k, card) in [
      pass.toLeft,
      pass.toPartner,
      pass.toRight,
    ].indexed) {
      if (known.isUnseen(card)) {
        playedAt[cardSlot(card)] = MoveSequence.heldBy(k);
      }
    }
  }
  return MoveSequence(moves, playedAt);
}
