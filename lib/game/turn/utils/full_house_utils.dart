import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/utils/card_utils.dart';

List<TichuTurn> getFullHouses(List<Card> input) {
  // Work on a copy: callers pass live hands.
  final cards = List<Card>.of(input);
  cards.removeWhere(
    (element) =>
        element.face == CardFace.dragon ||
        element.face == CardFace.dog ||
        // The Mah Jong only goes in straights (a Phoenix cannot pair it).
        element.face == CardFace.mahJong,
  );
  if (cards.length < 5) return [];

  final fullHouses = <TichuTurn>[];
  cards.sort(compareCards);

  // Faces in the order of the sorted cards, with their cards.
  final groups = groupByFace(cards);
  final tripled = [
    for (final group in groups)
      if (group.length >= 3) group,
  ];
  final paired = [
    for (final group in groups)
      if (group.length == 2) group,
  ];

  // TODO(fullHouse): there are many full house combinations when color of
  // card is taken into account.
  for (final triple in tripled) {
    final fullHouseCards = triple.sublist(0, 3);
    for (final pair in [
      for (final other in tripled)
        if (!identical(other, triple)) other,
      ...paired,
    ]) {
      fullHouses.add(
        TichuTurn(TurnType.fullHouse, fullHouseCards + pair.sublist(0, 2)),
      );
    }
  }

  final phoenix = cards.any((element) => element.face == CardFace.phoenix);
  if (phoenix) {
    // We can promote any pair to a triplet and then use any of the other
    // pairs to form a full house.
    for (final promoted in paired) {
      final phoenixCards = promoted.sublist(0, 2)
        ..add(Card.phoenix(promoted.first.value));
      for (final pair in [
        for (final other in paired)
          if (!identical(other, promoted)) other,
        ...tripled,
      ]) {
        fullHouses.add(
          TichuTurn(TurnType.fullHouse, phoenixCards + pair.sublist(0, 2)),
        );
      }
    }

    // We can also form full houses by promoting a single card to a pair.
    for (final triple in tripled) {
      final fullHouseCards = triple.sublist(0, 3);
      for (final single in groups) {
        if (single.length != 1 || single.first.face == CardFace.phoenix) {
          continue;
        }
        final pairCard = single.first;
        fullHouses.add(
          TichuTurn(
            TurnType.fullHouse,
            fullHouseCards + [pairCard, Card.phoenix(pairCard.value)],
          ),
        );
      }
    }
  }

  return fullHouses;
}
