import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/screens/game/schupf_selection.dart';

void main() {
  final two = Card(CardFace.two, CardColor.red);
  final three = Card(CardFace.three, CardColor.red);
  final four = Card(CardFace.four, CardColor.red);

  test('fills right, partner, left', () {
    var selection = const SchupfSelection();
    for (final (card, slot) in [
      (two, SchupfSlot.right),
      (three, SchupfSlot.partner),
      (four, SchupfSlot.left),
    ]) {
      expect(selection.nextFreeSlot, slot);
      expect(selection.isComplete, isFalse);
      selection = selection.withCard(slot, card);
      expect(selection[slot], card);
    }
    expect(selection.isComplete, isTrue);
    expect(selection.available([two, three, four]), isEmpty);
  });

  test('a card is in one slot at a time', () {
    final selection = const SchupfSelection()
        .withCard(SchupfSlot.right, two)
        .withCard(SchupfSlot.left, two);
    expect(selection[SchupfSlot.right], isNull);
    expect(selection[SchupfSlot.left], two);
    expect(selection.available([two, three]), [three]);
    expect(selection.without(SchupfSlot.left).available([two]), [two]);
  });
}
