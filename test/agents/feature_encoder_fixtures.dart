import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/game/turn/tichu_data.dart';

Card c(CardFace face, [CardColor color = CardColor.black]) =>
    Card(face, face.isRank ? color : CardColor.special);

int slot(String group, int i) => switch (group) {
  'hand' => handOffset + i,
  'played' => playedOffset + i,
  'unseen' => unseenOffset + i,
  'trick' => trickOffset + i,
  'seats' => seatsOffset + i,
  'self' => selfOffset + i,
  'history' => historyOffset + i,
  'claim' => claimOffset + i,
  'received' => receivedOffset + i,
  'passed' => passedOffset + i,
  _ => throw ArgumentError(group),
};
