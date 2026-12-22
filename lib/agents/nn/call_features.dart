import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/table_relationships.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// One-hot card slots received in this round's schupf from the left
/// opponent, the partner and the right opponent (3 × 56); all zeros before
/// the exchange. Lets a Tichu decision react to the partner's pass (a strong
/// card usually means "you go").
const int receivedFeatureCount = 3 * 56;

/// Per-decision call features: state features + received cards.
const int callFeatureCount = stateFeatureCount + receivedFeatureCount;

/// Received schupf cards of [playerId] as [receivedFeatureCount] values.
List<double> receivedSchupfFeatures(GameSnapshot snapshot, String playerId) {
  final out = List<double>.filled(receivedFeatureCount, 0);
  for (final (block, card) in receivedSchupfCards(snapshot, playerId)) {
    if (card != null) out[block * 56 + cardSlot(card)] = 1;
  }
  return out;
}

/// `(block, card)` for left opponent (0), partner (1), right opponent (2).
List<(int, Card?)> receivedSchupfCards(GameSnapshot snapshot, String playerId) {
  final table = TableRelationships(snapshot, playerId);
  final left = table.playerBySeat(table.leftSeat()).id;
  final right = table.playerBySeat(table.rightSeat()).id;
  final partner = table.partnerId;
  final sel = snapshot.schupfSelections;
  return [
    // My left neighbour passes to me as their right.
    (0, sel[left]?.toRight),
    (1, partner == null ? null : sel[partner]?.toPartner),
    // My right neighbour passes to me as their left.
    (2, sel[right]?.toLeft),
  ];
}

/// Call features (state + received cards) of [playerId].
List<double> callFeatures(GameSnapshot snapshot, String playerId) => [
  ...encodeStateFeatures(snapshot: snapshot, playerId: playerId),
  ...receivedSchupfFeatures(snapshot, playerId),
];
