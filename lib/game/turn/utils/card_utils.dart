import 'package:tichu/game/turn/tichu_data.dart';

// Returns true when all cards in the list have the same color.
bool uniformColor(List<Card> cards) {
  var uniformColor = true;
  var i = 0;
  while (i <= cards.length - 2) {
    if (cards[i].color != cards[i + 1].color) {
      uniformColor = false;
      break;
    }
    ++i;
  }

  return uniformColor;
}
