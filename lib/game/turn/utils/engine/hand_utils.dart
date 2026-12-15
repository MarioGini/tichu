import 'package:tichu/game/game_exceptions.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// Whether [candidate] is the card [card] stands for: the same face and color,
/// or the Phoenix whatever value [card] gives it.
bool _sameCard(Card card, Card candidate) => card.face == CardFace.phoenix
    ? candidate.face == CardFace.phoenix
    : candidate.face == card.face && candidate.color == card.color;

/// Whether [hand] holds every card of [cards] (each once).
bool handContainsAll(List<Card> hand, List<Card> cards) {
  final temp = List<Card>.from(hand);
  for (final card in cards) {
    final index = temp.indexWhere((candidate) => _sameCard(card, candidate));
    if (index == -1) return false;
    temp.removeAt(index);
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
