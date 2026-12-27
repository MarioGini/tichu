import 'package:tichu/game/game_exceptions.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// Whether [candidate] is the card [card] stands for: the same face and color,
/// or the Phoenix whatever value [card] gives it.
bool _sameCard(Card card, Card candidate) => card.face == CardFace.phoenix
    ? candidate.face == CardFace.phoenix
    : candidate.face == card.face && candidate.color == card.color;

/// Whether [hand] holds every card of [cards] (each once).
bool handContainsAll(List<Card> hand, List<Card> cards) {
  // The cards of [hand] already matched, as bits (a hand has at most 14).
  var used = 0;
  for (var c = 0; c < cards.length; c++) {
    var i = 0;
    while (i < hand.length &&
        (used & (1 << i) != 0 || !_sameCard(cards[c], hand[i]))) {
      i++;
    }
    if (i == hand.length) return false;
    used |= 1 << i;
  }
  return true;
}

void removeCardsFromHand(List<Card> hand, List<Card> cards) {
  for (final card in cards) {
    final index = hand.indexWhere((candidate) => _sameCard(card, candidate));
    if (index != -1) hand.removeAt(index);
  }
}

(Card toLeft, Card toPartner, Card toRight) fallbackSchupf(List<Card> hand) {
  if (hand.length < 3) {
    throw const IllegalActionException('Not enough cards to schupf.');
  }
  final sorted = List<Card>.from(hand)
    ..sort((a, b) => a.value.compareTo(b.value));
  return (sorted[0], sorted[1], sorted[2]);
}
