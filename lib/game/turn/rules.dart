import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/move_generator.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// The turn [cards] of [hand] make on [deck]'s trick, or null when the
/// rules do not allow it: no combination, one that does not beat the trick,
/// or one that ignores a wish the hand could fulfil.
TichuTurn? legalTurn(DeckState deck, List<Card> cards, Hand hand) {
  final single = cards.length == 1 && cards.first.face == CardFace.phoenix;
  final phoenix = single ? phoenixOn(deck.turn) : null;
  if (single && phoenix == null) return null;
  final turn = getTurn(phoenix == null ? cards : [phoenix]);
  if (turn.isInvalid || !beats(turn, deck.turn)) return null;
  if (!holdsFace(turn.cards, deck.wish) && mustPlayWish(deck, hand)) {
    return null;
  }
  return turn;
}

/// The Phoenix as a single on [top]: half a rank above another single, 1.5 on
/// a lead. Null on the Dragon, which it cannot beat.
Card? phoenixOn(TichuTurn top) {
  if (top.type != TurnType.single) return const Card.phoenix(1.5);
  return top.cards.first.face == CardFace.dragon
      ? null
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

/// Whether a player who may play [turns] on [deck] ([generateLegalTurns])
/// may pass instead: not on a lead, nor when the wish binds them.
bool mayPass(DeckState deck, List<TichuTurn> turns) =>
    !deck.isLead && (turns.isEmpty || !holdsFace(turns.first.cards, deck.wish));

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

/// Whether the wish on [deck] binds [hand]: it can play the wished rank on
/// the trick.
bool mustPlayWish(DeckState deck, Hand hand) {
  if (!hand.holds(deck.wish)) return false;
  final turns = generateLegalTurns(deck, hand);
  return turns.isNotEmpty && holdsFace(turns.first.cards, deck.wish);
}
