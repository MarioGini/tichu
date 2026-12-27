import 'package:tichu/game/turn/hand_masks.dart';
import 'package:tichu/game/turn/tichu_data.dart';

// Simple state machine that computes next wish based on previous wish and
// whether the wish has been satisfied or not.
CardFace computeNextWish(
  CardFace previousWish,
  TichuTurn currentTurn,
  CardFace inputWish,
) {
  if (inputWish != CardFace.none) {
    return inputWish;
  }
  if (holdsFace(currentTurn.cards, previousWish)) {
    return CardFace.none;
  } else {
    return previousWish;
  }
}

/// Whether [turn] disobeys [deck]'s wish: the hand ([cards]) holds the
/// wished rank and could play it, but [turn] does not.
bool mahJong(DeckState deck, TichuTurn turn, List<Card> cards) {
  final wish = deck.wish;
  return wish != CardFace.none &&
      holdsFace(cards, wish) &&
      !holdsFace(turn.cards, wish) &&
      canPlayWish(deck, cards);
}

/// Whether [cards] hold a card of [face].
bool holdsFace(List<Card> cards, CardFace face) {
  for (var i = 0; i < cards.length; i++) {
    if (cards[i].face == face) return true;
  }
  return false;
}

/// The hand of the wish checks (scratch: each check loads it).
final HandMasks _hand = HandMasks();

HandMasks _load(List<Card> cards) => _hand..load(cards);

/// Whether [cards] (holding the wished rank) can play it on [deck]'s
/// trick: in a bomb that beats it, or in a play of the trick's kind that
/// beats it.
bool canPlayWish(DeckState deck, List<Card> cards) {
  final hand = _load(cards);
  if (_bombPlaysWish(hand, deck)) return true;
  final table = deck.turn;
  final wish = deck.wish;
  final value = Card.getValue(wish);
  return switch (table.type) {
    TurnType.none || TurnType.empty || TurnType.dog => true,
    TurnType.single => value > table.value,
    TurnType.pair =>
      value > table.value && (hand.count(wish) >= 2 || hand.hasPhoenix),
    TurnType.triplet =>
      value > table.value &&
          (hand.count(wish) == 3 || (hand.hasPhoenix && hand.count(wish) == 2)),
    TurnType.pairStraight => hand.hasPairStraightWith(
      table.cards.length,
      table.value,
      wish.index,
    ),
    TurnType.straight => hand.hasStraightWith(
      table.cards.length,
      table.value,
      wish.index,
    ),
    TurnType.fullHouse => hand.hasFullHouseWith(table.value, wish.index),
    TurnType.bomb => false,
  };
}

/// Whether [hand] holds a bomb with the wished rank that may go on
/// [deck]'s trick (any bomb, on a bomb a higher one).
bool _bombPlaysWish(HandMasks hand, DeckState deck) {
  final best = hand.highestBombWith(deck.wish.index);
  return best != HandMasks.anything &&
      (deck.turn.type != TurnType.bomb || best > deck.turn.value);
}

/// Whether [face] is a valid wish target (2–A, excluding specials).
bool isWishableFace(CardFace face) => face.isRank;

/// Returns the default wish face derived from schupf selections.
///
/// The convention is to wish for the face of the card given to
/// Opponent 1 (UI right-side opponent for the human player), as this
/// target is preferred for the default Mahjong wish.
CardFace? defaultWishFaceFromSchupf({
  required Card? toLeft,
  required Card? toPartner,
  required Card? toRight,
}) => toLeft?.face;
