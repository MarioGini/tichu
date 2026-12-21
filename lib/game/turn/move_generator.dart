import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/turn_handler.dart';
import 'package:tichu/game/turn/utils/bomb_utils.dart';
import 'package:tichu/game/turn/utils/card_utils.dart';
import 'package:tichu/game/turn/utils/full_house_utils.dart';
import 'package:tichu/game/turn/utils/pair_straight_utils.dart';
import 'package:tichu/game/turn/utils/straight_utils.dart';

/// The legal plays of [hand] on [deck]: every play once by what it is (type,
/// ranks, Phoenix or not), whatever its suits. Of the same-rank cards a
/// single, pair or triplet takes those outside a straight-flush bomb first,
/// so the hand keeps every bomb another choice would keep; only the suits a
/// straight flush needs tell plays of the same ranks apart. With
/// [everySuit] each choice of suits is a play of its own (a person picks
/// the actual cards, see `GamePlayController.selectionAfterTap`).
List<TichuTurn> generateLegalTurns(
  DeckState deck,
  List<Card> hand, {
  bool everySuit = false,
}) {
  final turns = <TichuTurn>[];
  final handCopy = List<Card>.from(hand);
  final bombs = getBombs(List<Card>.from(hand));
  final suits = everySuit ? null : _SuitChoice(hand, bombs);

  if (deck.turn.type == TurnType.none ||
      deck.turn.type == TurnType.empty ||
      deck.turn.type == TurnType.dog) {
    turns.addAll(_generateAnyTurns(handCopy, bombs, suits));
    return turns;
  }

  switch (deck.turn.type) {
    case TurnType.single:
      turns.addAll(_generateSingles(handCopy, deck, suits));
    case TurnType.pair:
      turns.addAll(_generatePairs(handCopy, deck, suits));
    case TurnType.triplet:
      turns.addAll(_generateTriplets(handCopy, deck, suits));
    case TurnType.straight:
      turns.addAll(
        _plainStraights(
          getStraights(handCopy, deck.turn.cards.length),
          hand,
        ).where((turn) => validTurn(deck.turn, turn)),
      );
    case TurnType.pairStraight:
      turns.addAll(
        getPairStraights(
          handCopy,
          deck.turn.cards.length,
        ).where((turn) => validTurn(deck.turn, turn)),
      );
    case TurnType.fullHouse:
      turns.addAll(
        _botFullHouses(handCopy).where((turn) => validTurn(deck.turn, turn)),
      );
    case TurnType.bomb:
      turns.addAll(bombs.where((turn) => validTurn(deck.turn, turn)));
    case TurnType.dog:
    case TurnType.empty:
    case TurnType.none:
      break;
  }

  // Bombs can always be played on any trick type (Tichu rules).
  // Add them if we haven't already (i.e. not already in the bomb case).
  if (deck.turn.type != TurnType.bomb) {
    turns.addAll(bombs);
  }

  return turns;
}

/// Which of the same-rank cards a single, pair or triplet takes: those
/// outside every straight-flush bomb of the hand first; when the play must
/// take cards of a straight flush, the choice that keeps the most bomb
/// cards (a four of a kind is broken by any of its cards).
class _SuitChoice {
  final List<Card> _hand;
  final Set<Card> _inStraightFlush;

  _SuitChoice(this._hand, List<TichuTurn> bombs)
    : _inStraightFlush = {
        for (final bomb in bombs)
          if (bomb.cards.length >= 5) ...bomb.cards,
      };

  /// The [count] cards of [sameRank] to play.
  List<Card> take(List<Card> sameRank, int count) {
    if (sameRank.length <= count) return sameRank;
    final free = [
      for (final c in sameRank)
        if (!_inStraightFlush.contains(c)) c,
    ];
    if (free.length >= count) return free.sublist(0, count);
    final flush = [
      for (final c in sameRank)
        if (_inStraightFlush.contains(c)) c,
    ];
    final needed = count - free.length;
    List<Card>? best;
    var bestKept = -1;
    for (final chosen in _subsets(flush, needed)) {
      final rest = [
        for (final c in _hand)
          if (!chosen.contains(c)) c,
      ];
      final kept = _straightFlushCards(rest);
      if (kept > bestKept) {
        best = chosen;
        bestKept = kept;
      }
    }
    return [...free, ...best!];
  }

  static int _straightFlushCards(List<Card> cards) => {
    for (final bomb in getBombs(cards))
      if (bomb.cards.length >= 5) ...bomb.cards,
  }.length;

  /// The subsets of [cards] of [size], in order.
  static Iterable<List<Card>> _subsets(List<Card> cards, int size) sync* {
    if (size == 0) {
      yield const <Card>[];
      return;
    }
    for (var i = 0; i <= cards.length - size; i++) {
      for (final tail in _subsets(cards.sublist(i + 1), size - 1)) {
        yield [cards[i], ...tail];
      }
    }
  }
}

/// The full houses of [hand], each set of cards once: of two pairs and a
/// Phoenix only the higher reading, which beats everything the lower one
/// does (a person may still choose the lower one, see
/// `GamePlayController.fullHouseReadings`).
List<TichuTurn> _botFullHouses(List<Card> hand) => [
  for (final turn in getFullHouses(hand))
    if (!isLowerPhoenixReading(turn)) turn,
];

List<TichuTurn> _generateAnyTurns(
  List<Card> hand,
  List<TichuTurn> bombs,
  _SuitChoice? suits,
) {
  final turns = <TichuTurn>[];

  turns.addAll(_generateSingles(hand, null, suits));
  turns.addAll(_generatePairs(hand, null, suits));
  turns.addAll(_generateTriplets(hand, null, suits));
  turns.addAll(_generateAnyStraights(hand));
  turns.addAll(_generateAnyPairStraights(hand));
  turns.addAll(_botFullHouses(List<Card>.from(hand)));
  turns.addAll(bombs);

  return turns;
}

// Same as getStraights(hand, length) for length = 5, 6, ...; the
// candidates do not depend on the length, so they are built once.
List<TichuTurn> _generateAnyStraights(List<Card> hand) {
  final turns = <TichuTurn>[];
  final maxLength = hand.length;
  if (maxLength < 5) return turns;
  final candidates = allStraightCandidates(hand);
  for (var length = 5; length <= maxLength; length += 1) {
    turns.addAll(straightsOfLength(candidates, length));
  }
  return _plainStraights(turns, hand);
}

/// A straight in one suit is a bomb (listed with the bombs), never a plain
/// straight. Where another card of the same rank breaks the suit, that is
/// the plain straight; otherwise there is none.
List<TichuTurn> _plainStraights(List<TichuTurn> straights, List<Card> hand) => [
  for (final straight in straights)
    if (_inOneSuit(straight.cards)) ?_breakSuit(straight, hand) else straight,
];

bool _inOneSuit(List<Card> cards) =>
    cards.every((c) => c.color != CardColor.special) &&
    cards.every((c) => c.color == cards.first.color);

TichuTurn? _breakSuit(TichuTurn straight, List<Card> hand) {
  for (var i = straight.cards.length - 1; i >= 0; i--) {
    final card = straight.cards[i];
    for (final other in hand) {
      if (other.face == card.face && other.color != card.color) {
        final cards = [...straight.cards]..[i] = other;
        return TichuTurn(TurnType.straight, cards);
      }
    }
  }
  return null;
}

// Same as getPairStraights(hand, length) for length = 4, 6, ...
List<TichuTurn> _generateAnyPairStraights(List<Card> hand) {
  final turns = <TichuTurn>[];
  final maxLength = hand.length;
  if (maxLength < 4) return turns;
  final candidates = allPairStraightCandidates(hand);
  for (var length = 4; length <= maxLength; length += 2) {
    turns.addAll(pairStraightsOfLength(candidates, length));
  }
  return turns;
}

List<TichuTurn> _generateSingles(
  List<Card> hand,
  DeckState? deck,
  _SuitChoice? suits,
) {
  final turns = <TichuTurn>[];
  final (groups, phoenix) = _faceGroups(hand);
  for (final sameRank in groups) {
    for (final card in suits?.take(sameRank, 1) ?? sameRank) {
      final turn = TichuTurn(TurnType.single, [card]);
      if (deck == null || validTurn(deck.turn, turn)) {
        turns.add(turn);
      }
    }
  }

  if (phoenix) {
    if (deck == null) {
      turns.add(TichuTurn(TurnType.single, const [Card.phoenix(1.5)]));
    } else if (deck.turn.cards.isNotEmpty &&
        deck.turn.cards.first.face != CardFace.dragon) {
      turns.add(
        TichuTurn(TurnType.single, [Card.phoenix(deck.turn.value + 0.5)]),
      );
    }
  }

  return turns;
}

/// The cards of [hand] other than the Phoenix grouped by face
/// ([groupByFace]), and whether the hand holds the Phoenix.
(List<List<Card>>, bool) _faceGroups(List<Card> hand) {
  var phoenix = false;
  final nonPhoenix = <Card>[];
  for (final card in hand) {
    if (card.face == CardFace.phoenix) {
      phoenix = true;
    } else {
      nonPhoenix.add(card);
    }
  }
  return (groupByFace(nonPhoenix), phoenix);
}

List<TichuTurn> _generatePairs(
  List<Card> hand,
  DeckState? deck,
  _SuitChoice? suits,
) {
  final turns = <TichuTurn>[];
  final (groups, phoenixPresent) = _faceGroups(hand);

  for (final sameRank in groups) {
    if (_isForbiddenPairFace(sameRank.first.face)) {
      continue;
    }
    final faceCards = suits?.take(sameRank, 2) ?? sameRank;
    for (var i = 0; i < faceCards.length - 1; i++) {
      for (var j = i + 1; j < faceCards.length; j++) {
        final turn = TichuTurn(TurnType.pair, [faceCards[i], faceCards[j]]);
        if (deck == null || validTurn(deck.turn, turn)) {
          turns.add(turn);
        }
      }
    }
    if (phoenixPresent) {
      for (final card in suits?.take(sameRank, 1) ?? sameRank) {
        final turn = TichuTurn(TurnType.pair, [card, Card.phoenix(card.value)]);
        if (deck == null || validTurn(deck.turn, turn)) {
          turns.add(turn);
        }
      }
    }
  }

  return turns;
}

bool _isForbiddenPairFace(CardFace face) =>
    face == CardFace.mahJong || face == CardFace.dragon || face == CardFace.dog;

List<TichuTurn> _generateTriplets(
  List<Card> hand,
  DeckState? deck,
  _SuitChoice? suits,
) {
  final turns = <TichuTurn>[];
  final (groups, phoenixPresent) = _faceGroups(hand);

  for (final sameRank in groups) {
    final faceCards = suits?.take(sameRank, 3) ?? sameRank;
    for (var i = 0; i < faceCards.length - 2; i++) {
      for (var j = i + 1; j < faceCards.length - 1; j++) {
        for (var k = j + 1; k < faceCards.length; k++) {
          final turn = TichuTurn(TurnType.triplet, [
            faceCards[i],
            faceCards[j],
            faceCards[k],
          ]);
          if (deck == null || validTurn(deck.turn, turn)) {
            turns.add(turn);
          }
        }
      }
    }
    if (phoenixPresent) {
      final pairCards = suits?.take(sameRank, 2) ?? sameRank;
      for (var i = 0; i < pairCards.length - 1; i++) {
        for (var j = i + 1; j < pairCards.length; j++) {
          final turn = TichuTurn(TurnType.triplet, [
            pairCards[i],
            pairCards[j],
            Card.phoenix(pairCards[i].value),
          ]);
          if (deck == null || validTurn(deck.turn, turn)) {
            turns.add(turn);
          }
        }
      }
    }
  }

  return turns;
}
