import 'dart:typed_data';

import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// One-hot card slots received in this round's schupf from the left
/// opponent, the partner and the right opponent (3 × 56); all zeros before
/// the exchange. Lets a Tichu decision react to the partner's pass (a strong
/// card usually means "you go").
const int receivedFeatureCount = 3 * 56;

/// Per-decision call features: state features + received cards.
const int callFeatureCount = stateFeatureCount + receivedFeatureCount;

/// `(block, card)` for left opponent (0), partner (1), right opponent (2).
List<(int, Card?)> receivedSchupfCards(GameSnapshot snapshot, int seat) => [
  // My left neighbour passes to me as their right.
  (0, snapshot.schupf[(seat + 1) % 4]?.toRight),
  (1, snapshot.schupf[(seat + 2) % 4]?.toPartner),
  // My right neighbour passes to me as their left.
  (2, snapshot.schupf[(seat + 3) % 4]?.toLeft),
];

/// Call features (state + received cards) of [seat], in [into] (of
/// [callFeatureCount]) or a new list.
Float64List callFeatures(GameSnapshot snapshot, int seat, {Float64List? into}) {
  final out = FeatureEncoder(
    snapshot: snapshot,
    seat: seat,
    stateBuffer: into ?? Float64List(callFeatureCount),
  ).stateFeatures..fillRange(stateFeatureCount, callFeatureCount, 0);
  for (final (block, card) in receivedSchupfCards(snapshot, seat)) {
    if (card != null) out[stateFeatureCount + block * 56 + cardSlot(card)] = 1;
  }
  return out;
}
