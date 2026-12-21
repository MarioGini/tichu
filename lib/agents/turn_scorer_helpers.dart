part of 'turn_scorer.dart';

/// Table predicates and hand counts used by [TurnScoring].
extension _ScoringHelpers on TurnScoring {
  /// An opponent who called Tichu wins the trick with at most two cards
  /// left.
  bool _opponentTichuNearFinishWinningTrick(
    GameSnapshot snapshot,
    TableRelationships table,
    String? winnerId,
  ) {
    if (winnerId == null || !table.isOpponent(winnerId)) {
      return false;
    }
    final call = snapshot.scoreState.tichuCalls[winnerId] ?? TichuCall.none;
    if (call == TichuCall.none) {
      return false;
    }
    final count = (snapshot.hands[winnerId] ?? const <Card>[]).length;
    return count > 0 && count <= 2;
  }

  /// Extra plays [play] costs: change in plays-to-go-out
  /// ([HandShape.estPlays]), minus the one play it uses up. 0 = the play is
  /// a clean part of the plan; > 0 = it breaks a combo.
  int _planCost(TichuTurn play) {
    final played = [
      for (final c in play.cards)
        if (cardSlot(c) >= 0) cardSlot(c),
    ];
    final rest = [
      for (final slot in _handSlots)
        if (!played.remove(slot)) slot,
    ];
    return HandShape.fromSlots(rest).estPlays - (_estPlays - 1);
  }

  /// [_countLowSingletons] of the hand without [play]'s cards.
  int _lowSingletonsAfter(TichuTurn play) {
    final counts = Uint8List.fromList(_faceCounts);
    for (final c in play.cards) {
      final face = c.face.index;
      if (_isCounted(c.face) && counts[face] > 0 && _hand.contains(c)) {
        counts[face]--;
      }
    }
    return _countLowSingletons(counts);
  }
}

/// The cards the low-singleton count looks at: all but the Phoenix, Dragon
/// and Dog.
bool _isCounted(CardFace face) =>
    face != CardFace.phoenix && face != CardFace.dog && face != CardFace.dragon;

/// The faces held exactly once ([counts] per face index) of value 7 or
/// less: unpaired low cards, hard to get rid of.
int _countLowSingletons(Uint8List counts) {
  var count = 0;
  for (final face in CardFace.values) {
    if (counts[face.index] == 1 && Card.getValue(face) <= 7) count++;
  }
  return count;
}
