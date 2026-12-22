import 'package:meta/meta.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// Which schupf slot a card is assigned to, in the order taps and the
/// keyboard fill them.
enum SchupfSlot { right, partner, left }

/// The cards picked for the schupf so far, at most one per slot.
@immutable
class SchupfSelection {
  const SchupfSelection([this._cards = const {}]);

  final Map<SchupfSlot, Card> _cards;

  Card? operator [](SchupfSlot slot) => _cards[slot];

  bool get isComplete => nextFreeSlot == null;

  /// The slot the next card goes to; null once all are filled.
  SchupfSlot? get nextFreeSlot {
    for (final slot in SchupfSlot.values) {
      if (!_cards.containsKey(slot)) return slot;
    }
    return null;
  }

  /// With [card] in [slot], taken out of the slot it was in.
  SchupfSelection withCard(SchupfSlot slot, Card card) => SchupfSelection({
    for (final entry in _cards.entries)
      if (entry.value != card) entry.key: entry.value,
    slot: card,
  });

  /// With [slot] empty.
  SchupfSelection without(SchupfSlot slot) =>
      SchupfSelection({..._cards}..remove(slot));

  /// The cards of [hand] that are in no slot.
  List<Card> available(List<Card> hand) => [
    for (final card in hand)
      if (!_cards.containsValue(card)) card,
  ];
}
