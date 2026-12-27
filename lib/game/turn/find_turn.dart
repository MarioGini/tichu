import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/utils/card_utils.dart';
import 'package:tichu/game/turn/utils/full_house_utils.dart';
import 'package:tichu/game/turn/utils/pair_straight_utils.dart';
import 'package:tichu/game/turn/utils/straight_utils.dart';

// Returns null for invalid turns. The phoenix has already a dedicated value.
//
// A Phoenix value the rules do not allow in the combination (a rank outside
// 2..A, or not its partners' rank in a pair or triplet) is ignored: the
// cards are read as if the Phoenix had no value. Values come from clients
// (`CardDto`), so a pair 7 + Phoenix(9) must not be a pair of nines.
//
// The cards may be in any order; the list is not changed.
TichuTurn getTurn(List<Card> cards) {
  final turn = _detectTurn(cards);
  if (_phoenixFits(turn)) return turn;
  return _detectTurn([
    for (final card in cards)
      if (card.face == CardFace.phoenix)
        Card(CardFace.phoenix, CardColor.special)
      else
        card,
  ]);
}

/// Whether the Phoenix of [turn], if any, stands for a card it may be: in a
/// combination a rank 2..A, the rank of its partners in a pair or triplet.
/// A Phoenix single takes its value from the trick (`TurnHandler`).
bool _phoenixFits(TichuTurn turn) {
  if (turn.cards.length < 2) return true;
  final phoenix = _phoenixIn(turn.cards);
  if (phoenix == null) return true;
  final value = phoenix.value;
  if (value != value.roundToDouble() ||
      value < Card.getValue(CardFace.two) ||
      value > Card.getValue(CardFace.ace)) {
    return false;
  }
  return switch (turn.type) {
    TurnType.pair || TurnType.triplet => _othersWorth(turn.cards, value),
    _ => true,
  };
}

/// Whether every card of [cards] but the Phoenix has [value].
bool _othersWorth(List<Card> cards, double value) {
  for (var i = 0; i < cards.length; i++) {
    if (cards[i].face != CardFace.phoenix && cards[i].value != value) {
      return false;
    }
  }
  return true;
}

TichuTurn _detectTurn(List<Card> selected) {
  TichuTurn detectedTurn;

  if (_hasUnassignedPhoenix(selected)) {
    detectedTurn = _resolvePhoenixTurn(selected);
    if (!detectedTurn.isInvalid) {
      return detectedTurn;
    }
  }

  final cards = inOrder(selected);

  if (cards.length == 1) {
    // Single card is of type single, dragon or dog.
    detectedTurn = checkSingle(cards[0]);
  } else if (cards.length == 2) {
    // Two cards can only be a pair.
    detectedTurn = checkForPair(cards);
  } else if (cards.length == 3) {
    // Three cards can only be a triplet.
    detectedTurn = checkForTriplet(cards);
  } else if (cards.length == 4) {
    // Four cards can be a quartet bomb or pair straight.
    detectedTurn = checkForQuartet(cards);
  } else if (cards.length == 5) {
    // Five cards can be a full house or a straight.
    detectedTurn = checkFives(cards);
  } else {
    // Big turns can be straights or pair straights.
    detectedTurn = checkBigTurns(cards);
  }

  return detectedTurn;
}

/// The first Phoenix of [cards], or null.
Card? _phoenixIn(List<Card> cards) {
  for (var i = 0; i < cards.length; i++) {
    if (cards[i].face == CardFace.phoenix) return cards[i];
  }
  return null;
}

bool _hasUnassignedPhoenix(List<Card> cards) {
  for (var i = 0; i < cards.length; i++) {
    final card = cards[i];
    if (card.face == CardFace.phoenix &&
        card.value == Card.getValue(CardFace.phoenix)) {
      return true;
    }
  }
  return false;
}

TichuTurn _resolvePhoenixTurn(List<Card> cards) {
  // The cards other than the one Phoenix: [first] and [second] of them.
  var phoenixCount = 0;
  Card? first;
  Card? second;
  for (final card in cards) {
    if (card.face == CardFace.phoenix) {
      phoenixCount++;
    } else if (first == null) {
      first = card;
    } else {
      second ??= card;
    }
  }
  if (phoenixCount != 1) {
    return TichuTurn.invalid();
  }

  if (cards.length == 2 && !_isForbiddenPairFace(first!.face)) {
    return TichuTurn(TurnType.pair, _withPhoenixValue(cards, first.value));
  }

  if (cards.length == 3 && first!.value == second!.value) {
    return TichuTurn(TurnType.triplet, _withPhoenixValue(cards, first.value));
  }

  if (cards.length == 4) {
    final pairStraights = getPairStraights(cards, 4);
    final best = _bestTurn(pairStraights);
    if (best != null) return best;
  }

  if (cards.length == 5) {
    final fullHouses = getFullHouses(cards);
    final bestFullHouse = _bestTurn(fullHouses);
    if (bestFullHouse != null) return bestFullHouse;

    final straights = getStraights(cards, 5);
    final bestStraight = _bestTurn(straights);
    if (bestStraight != null) return bestStraight;
  }

  if (cards.length > 5) {
    final straights = getStraights(cards, cards.length);
    final bestStraight = _bestTurn(straights);
    if (bestStraight != null) return bestStraight;

    final pairStraights = getPairStraights(cards, cards.length);
    final bestPairStraight = _bestTurn(pairStraights);
    if (bestPairStraight != null) return bestPairStraight;
  }

  return TichuTurn.invalid();
}

List<Card> _withPhoenixValue(List<Card> cards, double value) => [
  for (final card in cards)
    if (card.face == CardFace.phoenix) Card.phoenix(value) else card,
];

/// The first of the highest [turns], or null.
TichuTurn? _bestTurn(List<TichuTurn> turns) {
  if (turns.isEmpty) return null;
  var best = turns.first;
  for (var i = 1; i < turns.length; i++) {
    if (turns[i].value > best.value) best = turns[i];
  }
  return best;
}

/// The turns of [checkSingle] by face and colour, each made once (the
/// Phoenix's value varies).
final List<TichuTurn?> _singles = List.filled(
  CardFace.values.length * CardColor.values.length,
  null,
);

// A single card can be either of turn type dog, dragon or single.
TichuTurn checkSingle(Card card) {
  if (card.face == CardFace.phoenix || card.face == CardFace.none) {
    return TichuTurn(TurnType.single, [card]);
  }
  return _singles[card.face.index * CardColor.values.length +
      card.color.index] ??= TichuTurn(
    card.face == CardFace.dog ? TurnType.dog : TurnType.single,
    List.unmodifiable([card]),
  );
}

TichuTurn checkForPair(List<Card> cards) {
  var possibleTurn = TichuTurn.invalid();

  if (cards.length == 2 &&
      !_isForbiddenPairFace(cards[0].face) &&
      !_isForbiddenPairFace(cards[1].face) &&
      (cards[0].value == cards[1].value ||
          cards[0].face == CardFace.phoenix ||
          cards[1].face == CardFace.phoenix)) {
    possibleTurn = TichuTurn(TurnType.pair, cards);
  }

  return possibleTurn;
}

bool _isForbiddenPairFace(CardFace face) =>
    face == CardFace.mahJong || face == CardFace.dragon || face == CardFace.dog;

TichuTurn checkForTriplet(List<Card> cards) {
  var possibleTurn = TichuTurn.invalid();

  if (cards.length == 3 &&
      ((cards[0].value == cards[1].value && cards[1].value == cards[2].value) ||
          _phoenixWithOneValue(cards))) {
    possibleTurn = TichuTurn(TurnType.triplet, cards);
  }

  return possibleTurn;
}

/// Whether [cards] hold a Phoenix and the others share one value.
bool _phoenixWithOneValue(List<Card> cards) {
  var phoenix = false;
  double? value;
  for (final card in cards) {
    if (card.face == CardFace.phoenix) {
      phoenix = true;
    } else if (value == null) {
      value = card.value;
    } else if (card.value != value) {
      return false;
    }
  }
  return phoenix && value != null;
}

TichuTurn checkForQuartet(List<Card> cards) {
  var possibleTurn = TichuTurn.invalid();

  if (cards.length == 4 &&
      _phoenixIn(cards) == null &&
      cards[0].value == cards[1].value &&
      cards[1].value == cards[2].value &&
      cards[2].value == cards[3].value) {
    // When all four cards have the same value and no phoenix is involved, we
    // have a quartet bomb.
    possibleTurn = TichuTurn(TurnType.bomb, cards);
  } else if (isPairStraight(cards)) {
    possibleTurn = TichuTurn(TurnType.pairStraight, cards);
  }

  return possibleTurn;
}

TichuTurn checkFives(List<Card> cards) {
  var possibleTurn = TichuTurn.invalid();

  final fullHouses = getFullHouses(cards);
  // A Phoenix that already has a value (two pairs + Phoenix, where the
  // player chose which pair it joins) keeps it; otherwise the higher
  // reading.
  final assigned = _phoenixIn(cards)?.value;
  TichuTurn? best;
  if (assigned != null && assigned != Card.getValue(CardFace.phoenix)) {
    for (final turn in fullHouses) {
      if (phoenixValueIn(turn) == assigned &&
          (best == null || turn.value > best.value)) {
        best = turn;
      }
    }
  }
  best ??= _bestTurn(fullHouses);
  if (best != null) {
    possibleTurn = best;
  } else if (isStraight(cards)) {
    if (uniformColor(cards)) {
      possibleTurn = TichuTurn(TurnType.bomb, cards);
    } else {
      possibleTurn = TichuTurn(TurnType.straight, cards);
    }
  }

  return possibleTurn;
}

// For selections with six or more cards. That can only be a straight or pair
// straight. Uniformly colored straights are bombs.
TichuTurn checkBigTurns(List<Card> cards) {
  var possibleTurn = TichuTurn.invalid();

  if (isStraight(cards)) {
    if (uniformColor(cards)) {
      possibleTurn = TichuTurn(TurnType.bomb, cards);
    } else {
      possibleTurn = TichuTurn(TurnType.straight, cards);
    }
  } else if (isPairStraight(cards)) {
    possibleTurn = TichuTurn(TurnType.pairStraight, cards);
  }

  return possibleTurn;
}
