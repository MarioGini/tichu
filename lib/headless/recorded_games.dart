import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/game/card_identifiers.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// The seats of headless games, and of the games they record.
const headlessPlayers = [
  GamePlayer(id: 'auto_1', name: 'P1', seat: 0, type: PlayerType.automated),
  GamePlayer(id: 'auto_2', name: 'P2', seat: 1, type: PlayerType.automated),
  GamePlayer(id: 'auto_3', name: 'P3', seat: 2, type: PlayerType.automated),
  GamePlayer(id: 'auto_4', name: 'P4', seat: 3, type: PlayerType.automated),
];

final Map<int, Card> _bySlot = {
  for (final c in cardIdentifiers.values) cardSlot(c): c,
};

/// The card at [slot] ([cardSlot]).
Card cardOfSlot(int slot) => _bySlot[slot]!;

/// The action of a recorded round's `actions` entry.
GameAction decodeRecordedAction(List<dynamic> a) {
  final id = headlessPlayers[a[0] as int].id;
  return switch (a[1] as String) {
    'g' => GrandTichuDecisionAction(playerId: id, call: a[2] == 1),
    't' => CallTichuAction(playerId: id),
    'G' => CallGrandTichuAction(playerId: id),
    's' => SchupfAction(
      playerId: id,
      toLeft: cardOfSlot(a[2] as int),
      toPartner: cardOfSlot(a[3] as int),
      toRight: cardOfSlot(a[4] as int),
    ),
    'a' => AcknowledgeSchupfAction(playerId: id),
    'p' => PlayTurnAction(
      playerId: id,
      cards: [for (final s in a[2] as List<dynamic>) cardOfSlot(s as int)],
      inputWish: CardFace.values[a[3] as int],
    ),
    'x' => PassAction(playerId: id),
    'd' => GiveDragonAction(
      playerId: id,
      targetPlayerId: headlessPlayers[a[2] as int].id,
    ),
    'c' => ConfirmOpponentTurnAction(playerId: id),
    final other => throw StateError('unknown action code $other'),
  };
}

/// Deals the recorded round [record] in [state] ([round] > 0 starts a new
/// round first): the first 8 cards in hand, the other 6 reserved.
void dealRecordedRound(
  GameEngine engine,
  GameEngineState state,
  Map<String, dynamic> record,
  int round,
) {
  if (round > 0) engine.startNewRound(state);
  final deal = record['deal'] as List<dynamic>;
  for (var seat = 0; seat < 4; seat++) {
    final cards = [
      for (final s in deal[seat] as List<dynamic>) cardOfSlot(s as int),
    ];
    state.hands[headlessPlayers[seat].id] = cards.sublist(0, 8);
    state.reservedHands[headlessPlayers[seat].id] = cards.sublist(8);
  }
}
