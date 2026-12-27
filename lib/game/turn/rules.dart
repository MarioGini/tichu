import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/hand_masks.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// The turn [cards] of [hand] make on [deck]'s trick, or null when the
/// rules do not allow it: no combination, one that does not beat the trick,
/// or one that ignores a wish the hand could fulfil.
TichuTurn? legalTurn(DeckState deck, List<Card> cards, List<Card> hand) {
  final single = cards.length == 1 && cards.first.face == CardFace.phoenix;
  final turn = getTurn(single ? [_phoenixOn(deck.turn)] : cards);
  if (turn.isInvalid || !beats(turn, deck.turn)) return null;
  if (!holdsFace(turn.cards, deck.wish) && mustPlayWish(deck, hand)) {
    return null;
  }
  return turn;
}

/// The Phoenix as a single on [top], which sets its value whatever value it
/// came with: half a rank above a single, 1.5 on a lead. It cannot beat the
/// Dragon (without a value it beats nothing).
Card _phoenixOn(TichuTurn top) {
  if (top.type != TurnType.single) return const Card.phoenix(1.5);
  return top.cards.first.face == CardFace.dragon
      ? Card(CardFace.phoenix, CardColor.special)
      : Card.phoenix(top.value + 0.5);
}

/// Whether [turn] may go on [top].
bool beats(TichuTurn turn, TichuTurn top) => switch (top.type) {
  TurnType.empty || TurnType.none || TurnType.dog => true,
  _ when turn.type != top.type => turn.type == TurnType.bomb,
  TurnType.straight || TurnType.pairStraight =>
    turn.cards.length == top.cards.length && turn.value > top.value,
  _ => turn.value > top.value,
};

/// Whether the player holding [hand] may pass.
bool mayPass(DeckState deck, List<Card> hand) =>
    !deck.isLead && !mustPlayWish(deck, hand);

/// Whether [cards] hold a card of [face].
bool holdsFace(List<Card> cards, CardFace face) {
  for (var i = 0; i < cards.length; i++) {
    if (cards[i].face == face) return true;
  }
  return false;
}

/// Whether [card] and [other] are the same card of the deck, whatever the
/// Phoenix stands for.
bool sameCard(Card card, Card other) =>
    card.face == other.face && card.color == other.color;

/// Whether [hand] holds every card of [cards] (each once).
bool holdsAll(List<Card> hand, List<Card> cards) {
  // The cards of [hand] already matched, as bits (a hand has at most 14).
  var used = 0;
  for (var c = 0; c < cards.length; c++) {
    var i = 0;
    while (i < hand.length &&
        (used & (1 << i) != 0 || !sameCard(cards[c], hand[i]))) {
      i++;
    }
    if (i == hand.length) return false;
    used |= 1 << i;
  }
  return true;
}

/// Takes [cards] out of [hand].
void takeCards(List<Card> hand, List<Card> cards) {
  for (var c = 0; c < cards.length; c++) {
    for (var i = 0; i < hand.length; i++) {
      if (sameCard(cards[c], hand[i])) {
        hand.removeAt(i);
        break;
      }
    }
  }
}

final HandMasks _hand = HandMasks();

/// Whether the wish on [deck] binds [cards]: they hold the wished rank and
/// can play it on the trick, in a bomb that beats it or in a play of the
/// trick's kind that does.
bool mustPlayWish(DeckState deck, List<Card> cards) {
  final wish = deck.wish;
  if (wish == CardFace.none || !holdsFace(cards, wish)) return false;
  final hand = _hand..load(cards);
  final table = deck.turn;
  final bomb = hand.highestBombWith(wish.index);
  if (bomb != HandMasks.anything &&
      (table.type != TurnType.bomb || bomb > table.value)) {
    return true;
  }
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
