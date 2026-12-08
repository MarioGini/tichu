import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/utils/card_utils.dart';

// Removes cards with duplicate face from list.
List<Card> removeDuplicates(List<Card> cards) {
  if (cards.isEmpty) return [];

  final removedDuplicates = List<Card>.from(cards);

  removedDuplicates.sort(compareCards);
  var k = 0;
  while (true) {
    if (k == removedDuplicates.length - 1) break;
    if (removedDuplicates[k].value == removedDuplicates[k + 1].value) {
      removedDuplicates.removeAt(k + 1);
    } else {
      ++k;
    }
  }

  return removedDuplicates;
}

// Returns all possible straights in the list with the desired length, one
// per set of ranks (suits aside). Straight bombs are not converted to bombs.
List<TichuTurn> getStraights(List<Card> input, int desiredLength) =>
    straightsOfLength(allStraightCandidates(input), desiredLength);

/// The straights of [desiredLength] among [candidates] (from
/// [allStraightCandidates]), one per set of ranks: the same top card with or
/// without the Phoenix are different plays (they keep different cards).
/// Lets callers that need every length build the candidates once.
List<TichuTurn> straightsOfLength(
  List<TichuTurn> candidates,
  int desiredLength,
) {
  // Pure and Phoenix straights and their permutations repeat each other.
  final seen = <(int, int)>{};
  return [
    for (final s in candidates)
      if (s.cards.length == desiredLength && seen.add(_rankKey(s.cards))) s,
  ];
}

/// The ranks of a straight in order, the Phoenix marked as such: one code
/// of 7 bits per card (twice the value, the Phoenix flag, never 0), seven
/// cards per int. Equal keys for equal rank lists only.
(int, int) _rankKey(List<Card> cards) {
  var low = 0;
  var high = 0;
  for (var i = 0; i < cards.length; i++) {
    final c = cards[i];
    final code =
        1 +
        (c.face == CardFace.phoenix ? 1 : 0) +
        2 * (2 * c.value).round().clamp(0, 62);
    if (i < 7) {
      low = low * 128 + code;
    } else {
      high = high * 128 + code;
    }
  }
  return (low, high);
}

/// Whether [hand] may hold a straight: some five consecutive ranks with all
/// five held, or four with the Phoenix (which fills at most one). A cheap
/// necessary condition before [allStraightCandidates] builds them.
bool _mayHoldStraight(List<Card> hand) {
  if (hand.length < 5) return false;
  var ranks = 0;
  var phoenix = false;
  for (final card in hand) {
    switch (card.face) {
      case CardFace.phoenix:
        phoenix = true;
      case CardFace.dragon || CardFace.dog || CardFace.none:
        break;
      case _:
        ranks |= 1 << card.value.toInt();
    }
  }
  for (var low = 1; low <= 10; low++) {
    var held = 0;
    for (var r = low; r < low + 5; r++) {
      if (ranks & (1 << r) != 0) held++;
    }
    if (held == 5 || (phoenix && held == 4)) return true;
  }
  return false;
}

/// Every straight in [input] of any length, before the per-length filter
/// of [getStraights] (may hold several straights of the same value).
List<TichuTurn> allStraightCandidates(List<Card> input) {
  if (!_mayHoldStraight(input)) return <TichuTurn>[];
  // Work on a copy: callers pass live hands.
  final cards = List<Card>.of(input);
  final straights = <TichuTurn>[];

  // To find straights, we remove duplicates, dragon and dog.
  cards.removeWhere(
    (element) =>
        element.face == CardFace.dragon || element.face == CardFace.dog,
  );
  final uniqueCards = removeDuplicates(cards);

  // No logic required when less then five cards remain.
  if (uniqueCards.length < 5) return straights;

  // Look for consecutive cards and add segments that have length of at least
  // five.
  final connected = findConnectedCards(uniqueCards);
  for (final sequence in connected) {
    if (sequence.endIdx - sequence.beginIdx >= 4) {
      straights.add(
        TichuTurn(
          TurnType.straight,
          uniqueCards.sublist(sequence.beginIdx, sequence.endIdx + 1),
        ),
      );
    }
  }

  if (uniqueCards.any((element) => element.face == CardFace.phoenix)) {
    final phoenixStraights = <TichuTurn>[];
    // The Phoenix extends every segment of at least four cards, above it
    // (up to an ace) and below it (down to a two; the Mah Jong is a 1).
    for (final sequence in connected) {
      if (sequence.endIdx - sequence.beginIdx >= 3) {
        final segment = uniqueCards.sublist(
          sequence.beginIdx,
          sequence.endIdx + 1,
        );
        final top = uniqueCards[sequence.beginIdx].value;
        final bottom = uniqueCards[sequence.endIdx].value;
        for (final value in [top + 1, bottom - 1]) {
          if (value < 2 || value > Card.getValue(CardFace.ace)) continue;
          final phoenixCards = [...segment, Card.phoenix(value)]
            ..sort(compareCards);
          phoenixStraights.add(TichuTurn(TurnType.straight, phoenixCards));
        }
      }
    }

    // Look for single card gaps in segments add add phoenix there as well.
    for (var i = 1; i < connected.length; ++i) {
      if (uniqueCards[connected[i].beginIdx].value + 2 ==
              uniqueCards[connected[i - 1].endIdx].value &&
          (connected[i].endIdx -
                  connected[i].beginIdx +
                  connected[i - 1].endIdx -
                  connected[i - 1].beginIdx >=
              2)) {
        final phoenixCards = uniqueCards.sublist(
          connected[i - 1].beginIdx,
          connected[i].endIdx + 1,
        );
        phoenixCards.add(
          Card.phoenix(uniqueCards[connected[i].beginIdx].value + 1),
        );
        phoenixCards.sort(compareCards);
        phoenixStraights.add(TichuTurn(TurnType.straight, phoenixCards));
      }
    }

    straights.addAll(phoenixStraights);
  }

  // Add permutations (every shorter straight inside a longer one).
  final allStraights = <TichuTurn>[];
  for (final straight in straights) {
    allStraights.addAll(getStraightPermutations(straight.cards));
  }
  return allStraights;
}

// Adds straight permutations which are all possible shorter straight
// combinations that are possible within a longer straight.
List<TichuTurn> getStraightPermutations(List<Card> input) {
  assert(isStraight(input), 'cards must form a valid straight');
  // Sort explicitly: slicing below relies on descending order, and
  // phoenix-padded inputs are not sorted.
  final cards = List<Card>.of(input)..sort(compareCards);
  final straightPermutations = <TichuTurn>[TichuTurn(TurnType.straight, cards)];
  var currentPermutationLength = cards.length - 1;

  while (currentPermutationLength >= 5) {
    for (var i = 0; i + currentPermutationLength <= cards.length; ++i) {
      final subSet = cards.sublist(i, i + currentPermutationLength);
      straightPermutations.add(TichuTurn(TurnType.straight, subSet));
    }
    --currentPermutationLength;
  }
  return straightPermutations;
}

// Returns true when the cards form a valid straight.
bool isStraight(List<Card> input) {
  final cards = List<Card>.of(input);
  var isStraight = true;

  // Straights cannot contain dragon or dog, and must consist of at least five
  // cards.
  if (cards.any(
        (element) =>
            element.face == CardFace.dragon || element.face == CardFace.dog,
      ) ||
      cards.length < 5) {
    isStraight = false;
  }

  if (isStraight) {
    cards.sort(compareCards);
    var i = 0;

    while (i < cards.length - 1) {
      if (cards[i].value != cards[i + 1].value + 1) {
        isStraight = false;
        break;
      }
      ++i;
    }
  }

  return isStraight;
}
