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
  final phoenix = turn.cards.where((c) => c.face == CardFace.phoenix);
  if (phoenix.isEmpty) return true;
  final value = phoenix.first.value;
  if (value != value.roundToDouble() ||
      value < Card.getValue(CardFace.two) ||
      value > Card.getValue(CardFace.ace)) {
    return false;
  }
  return switch (turn.type) {
    TurnType.pair || TurnType.triplet => turn.cards.every(
      (c) => c.face == CardFace.phoenix || c.value == value,
    ),
    _ => true,
  };
}

TichuTurn _detectTurn(List<Card> cards) {
  TichuTurn detectedTurn;

  if (_hasUnassignedPhoenix(cards)) {
    detectedTurn = _resolvePhoenixTurn(cards);
    if (detectedTurn != TichuTurn.invalid()) {
      return detectedTurn;
    }
  }

  cards.sort(compareCards);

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

bool _hasUnassignedPhoenix(List<Card> cards) => cards.any(
  (card) =>
      card.face == CardFace.phoenix &&
      card.value == Card.getValue(CardFace.phoenix),
);

TichuTurn _resolvePhoenixTurn(List<Card> cards) {
  final phoenixCount = cards
      .where((card) => card.face == CardFace.phoenix)
      .length;
  if (phoenixCount != 1) {
    return TichuTurn.invalid();
  }

  if (cards.length == 2) {
    final nonPhoenix = cards
        .where((card) => card.face != CardFace.phoenix)
        .toList();
    if (nonPhoenix.length == 1 &&
        !_isForbiddenPairFace(nonPhoenix.first.face)) {
      final matched = _withPhoenixValue(cards, nonPhoenix.first.value);
      return TichuTurn(TurnType.pair, matched);
    }
  }

  if (cards.length == 3) {
    final nonPhoenix = cards
        .where((card) => card.face != CardFace.phoenix)
        .toList();
    if (nonPhoenix.length == 2 && nonPhoenix[0].value == nonPhoenix[1].value) {
      final matched = _withPhoenixValue(cards, nonPhoenix[0].value);
      return TichuTurn(TurnType.triplet, matched);
    }
  }

  if (cards.length == 4) {
    final pairStraights = getPairStraights(List<Card>.from(cards), 4);
    final best = _bestTurn(pairStraights);
    if (best != null) return best;
  }

  if (cards.length == 5) {
    final fullHouses = getFullHouses(List<Card>.from(cards));
    final bestFullHouse = _bestTurn(fullHouses);
    if (bestFullHouse != null) return bestFullHouse;

    final straights = getStraights(List<Card>.from(cards), 5);
    final bestStraight = _bestTurn(straights);
    if (bestStraight != null) return bestStraight;
  }

  if (cards.length > 5) {
    final straights = getStraights(List<Card>.from(cards), cards.length);
    final bestStraight = _bestTurn(straights);
    if (bestStraight != null) return bestStraight;

    final pairStraights = getPairStraights(
      List<Card>.from(cards),
      cards.length,
    );
    final bestPairStraight = _bestTurn(pairStraights);
    if (bestPairStraight != null) return bestPairStraight;
  }

  return TichuTurn.invalid();
}

List<Card> _withPhoenixValue(List<Card> cards, double value) => cards
    .map((card) => card.face == CardFace.phoenix ? Card.phoenix(value) : card)
    .toList();

TichuTurn? _bestTurn(List<TichuTurn> turns) {
  if (turns.isEmpty) return null;
  return turns.reduce(
    (current, next) => compareTurns(current, next) <= 0 ? current : next,
  );
}

// A single card can be either of turn type dog, dragon or single.
TichuTurn checkSingle(Card card) {
  if (card.face == CardFace.dog) {
    return TichuTurn(TurnType.dog, [card]);
  }
  return TichuTurn(TurnType.single, [card]);
}

TichuTurn checkForPair(List<Card> cards) {
  var possibleTurn = TichuTurn.invalid();

  if (cards.length == 2 &&
      !cards.any((card) => _isForbiddenPairFace(card.face)) &&
      (cards[0].value == cards[1].value ||
          cards.any((card) => card.face == CardFace.phoenix))) {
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
          (cards.any((card) => card.face == CardFace.phoenix) &&
              cards
                      .where((card) => card.face != CardFace.phoenix)
                      .map((card) => card.value)
                      .toSet()
                      .length ==
                  1))) {
    possibleTurn = TichuTurn(TurnType.triplet, cards);
  }

  return possibleTurn;
}

TichuTurn checkForQuartet(List<Card> cards) {
  var possibleTurn = TichuTurn.invalid();

  if (cards.length == 4 &&
      cards.every((element) => element.face != CardFace.phoenix) &&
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

  var fullHouses = getFullHouses(List<Card>.from(cards));
  // A Phoenix that already has a value (two pairs + Phoenix, where the
  // player chose which pair it joins) keeps it; otherwise the higher
  // reading.
  final assigned = cards
      .where((card) => card.face == CardFace.phoenix)
      .map((card) => card.value)
      .where((value) => value != Card.getValue(CardFace.phoenix));
  if (assigned.isNotEmpty) {
    final chosen = fullHouses
        .where((turn) => phoenixValueIn(turn) == assigned.first)
        .toList();
    if (chosen.isNotEmpty) fullHouses = chosen;
  }
  if (fullHouses.isNotEmpty) {
    var best = fullHouses.first;
    for (var i = 1; i < fullHouses.length; i++) {
      if (fullHouses[i].value > best.value) {
        best = fullHouses[i];
      }
    }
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
