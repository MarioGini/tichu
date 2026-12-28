import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/move_generator.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// [play] of [hand] as it lies on [deck]'s trick (the Phoenix alone takes its
/// value from it), or null when the rules do not allow it: no combination,
/// cards not in the hand, a play that does not beat the trick or one that
/// ignores a wish the hand could fulfil.
TichuTurn? legalTurn(DeckState deck, TichuTurn play, Hand hand) {
  var turn = play;
  if (play.length == 1 && play.hand.hasPhoenix) {
    final phoenix = phoenixOn(deck.turn);
    if (phoenix == null) return null;
    turn = singleTurn(phoenix);
  } else if (play.length == 1 && play.hand.hasDog) {
    // The move generator lists it as a single.
    turn = singleTurn(play.cards.single);
  }
  final legal =
      !turn.isInvalid &&
      hand.containsAll(turn.hand) &&
      beats(turn, deck.turn) &&
      (turn.hand.holds(deck.wish) || !mustPlayWish(deck, hand));
  return legal ? turn : null;
}

/// The Phoenix as a single on [top]: half a rank above another single, 1.5 on
/// a lead. Null on the Dragon, which it cannot beat.
Card? phoenixOn(TichuTurn top) {
  if (top.type != TurnType.single) return const Card.phoenix(1.5);
  return top.hand.hasDragon ? null : Card.phoenix(top.value + 0.5);
}

/// Whether [turn] may go on [top].
bool beats(TichuTurn turn, TichuTurn top) => switch (top.type) {
  TurnType.empty || TurnType.none || TurnType.dog => true,
  _ when turn.type != top.type => turn.type == TurnType.bomb,
  TurnType.straight ||
  TurnType.pairStraight => turn.length == top.length && turn.value > top.value,
  _ => turn.value > top.value,
};

/// Whether a player who may play [turns] on [deck] ([generateLegalTurns])
/// may pass instead: not on a lead, nor when the wish binds them.
bool mayPass(DeckState deck, List<TichuTurn> turns) =>
    !deck.isLead && (turns.isEmpty || !turns.first.hand.holds(deck.wish));

/// Whether [card] and [other] are the same card of the deck, whatever the
/// Phoenix stands for.
bool sameCard(Card card, Card other) =>
    card.face == other.face && card.color == other.color;

/// Whether the wish on [deck] binds [hand]: it can play the wished rank on
/// the trick.
bool mustPlayWish(DeckState deck, Hand hand) {
  if (!hand.holds(deck.wish)) return false;
  final turns = generateLegalTurns(deck, hand);
  return turns.isNotEmpty && turns.first.hand.holds(deck.wish);
}
