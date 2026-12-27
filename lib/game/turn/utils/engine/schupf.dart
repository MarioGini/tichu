import 'package:tichu/game/engine_state.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_exceptions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/utils/engine/hand_utils.dart';

void applySchupfSelection(GameEngineState state, SchupfAction action) {
  if (state.schupfSelections.containsKey(action.playerId)) {
    return;
  }

  final hand = state.hands[action.playerId] ?? <Card>[];
  var resolvedAction = action;
  var selected = [action.toLeft, action.toPartner, action.toRight];
  if (!handContainsAll(hand, selected)) {
    final (toLeft, toPartner, toRight) = fallbackSchupf(hand);
    resolvedAction = SchupfAction(
      playerId: action.playerId,
      toLeft: toLeft,
      toPartner: toPartner,
      toRight: toRight,
    );
    selected = [toLeft, toPartner, toRight];
    if (!handContainsAll(hand, selected)) {
      throw const IllegalActionException('Schupf cards are not in hand.');
    }
  }

  state.schupfSelections[action.playerId] = resolvedAction;
  _maybeFinalizeSchupf(state);
}

void applyAcknowledgeSchupf(
  GameEngineState state,
  AcknowledgeSchupfAction action,
) {
  // Cards are already merged into hands during finalization.
  // Acknowledgment just clears the receipt UI metadata.
  state.schupfReceipts.remove(action.playerId);
  state.schupfPendingAdditions.remove(action.playerId);
}

bool hasPendingSchupfReceiptsForPlayer(GameEngineState state, String playerId) {
  final receipts = state.schupfReceipts[playerId];
  if (receipts == null || receipts.isEmpty) return false;
  // No closure: one would be allocated on entry, for every move of a playout.
  for (final player in state.players) {
    if (player.id == playerId) return player.type == PlayerType.human;
  }
  return state.players.first.type == PlayerType.human;
}

bool hasPendingHumanSchupfReceipts(GameEngineState state) {
  for (final player in state.players) {
    if (player.type != PlayerType.human) continue;
    final receipts = state.schupfReceipts[player.id];
    if (receipts != null && receipts.isNotEmpty) {
      return true;
    }
  }
  return false;
}

void _maybeFinalizeSchupf(GameEngineState state) {
  if (state.schupfSelections.length < state.players.length) {
    return;
  }

  final seatToPlayer = {
    for (final player in state.players) player.seat: player.id,
  };
  final idToSeat = {for (final player in state.players) player.id: player.seat};
  final additions = <String, List<Card>>{};
  final receipts = <String, List<SchupfReceipt>>{};

  for (final entry in state.schupfSelections.entries) {
    final sourceId = entry.key;
    final selection = entry.value;
    final sourcePlayer = state.players.firstWhere((p) => p.id == sourceId);
    final leftId = seatToPlayer[(sourcePlayer.seat + 1) % 4]!;
    final partnerId = seatToPlayer[(sourcePlayer.seat + 2) % 4]!;
    final rightId = seatToPlayer[(sourcePlayer.seat + 3) % 4]!;

    final sourceHand = state.hands[sourceId] ?? <Card>[];
    removeCardsFromHand(sourceHand, [
      selection.toLeft,
      selection.toPartner,
      selection.toRight,
    ]);

    additions.putIfAbsent(leftId, () => <Card>[]).add(selection.toLeft);
    additions.putIfAbsent(partnerId, () => <Card>[]).add(selection.toPartner);
    additions.putIfAbsent(rightId, () => <Card>[]).add(selection.toRight);

    _addSchupfReceipt(
      receipts,
      recipientId: leftId,
      fromPlayerId: sourceId,
      direction: _schupfDirectionForRecipient(idToSeat, sourceId, leftId),
      card: selection.toLeft,
    );
    _addSchupfReceipt(
      receipts,
      recipientId: partnerId,
      fromPlayerId: sourceId,
      direction: _schupfDirectionForRecipient(idToSeat, sourceId, partnerId),
      card: selection.toPartner,
    );
    _addSchupfReceipt(
      receipts,
      recipientId: rightId,
      fromPlayerId: sourceId,
      direction: _schupfDirectionForRecipient(idToSeat, sourceId, rightId),
      card: selection.toRight,
    );
  }

  // Keep the round's exchange visible (bots read what they were passed).
  state.completedSchupfSelections
    ..clear()
    ..addAll(state.schupfSelections);
  state.schupfSelections.clear();

  // Merge received cards directly into hands so _startingPlayerIndex
  // can simply check who holds the Mahjong.
  for (final entry in additions.entries) {
    final hand = state.hands[entry.key];
    hand?.addAll(entry.value);
  }

  // Keep additions as UI metadata so the receipt screen can display them.
  state.schupfPendingAdditions
    ..clear()
    ..addAll({
      for (final entry in additions.entries)
        entry.key: List<Card>.from(entry.value),
    });
  state.schupfReceipts
    ..clear()
    ..addAll(receipts);
  state.phase = GamePhase.play;
  state.deck = DeckState(TichuTurn(TurnType.empty, const []), state.deck.wish);
  state.consecutivePasses = 0;
  state.lastPlayedBy = null;
  state.lastPlayedTurn = null;
  state.currentPlayerIndex = _startingPlayerIndex(state);
}

SchupfDirection _schupfDirectionForRecipient(
  Map<String, int> idToSeat,
  String fromPlayerId,
  String recipientId,
) {
  final fromSeat = idToSeat[fromPlayerId] ?? 0;
  final recipientSeat = idToSeat[recipientId] ?? 0;
  if (fromSeat == (recipientSeat + 1) % 4) {
    return SchupfDirection.left;
  }
  if (fromSeat == (recipientSeat + 2) % 4) {
    return SchupfDirection.partner;
  }
  return SchupfDirection.right;
}

void _addSchupfReceipt(
  Map<String, List<SchupfReceipt>> receipts, {
  required String recipientId,
  required String fromPlayerId,
  required SchupfDirection direction,
  required Card card,
}) {
  receipts
      .putIfAbsent(recipientId, () => <SchupfReceipt>[])
      .add(
        SchupfReceipt(
          card: card,
          fromPlayerId: fromPlayerId,
          direction: direction,
        ),
      );
}

int _startingPlayerIndex(GameEngineState state) {
  for (var i = 0; i < state.players.length; i++) {
    final playerId = state.players[i].id;
    final hand = state.hands[playerId] ?? const <Card>[];
    if (hand.any((card) => card.face == CardFace.mahJong)) {
      return i;
    }
  }
  return 0;
}
