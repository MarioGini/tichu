import 'package:tichu/agents/legal_play_guard.dart';
import 'package:tichu/agents/table_relationships.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/game/turn/move_generator.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// The hard rules every bot plays by, whatever chooses its moves: what it
/// may choose from at its turn, and when it may still call Tichu.

/// The turns [playerId] chooses among in [snapshot]: the legal turns
/// (the wish applied), after the partner-Tichu rule, and whether passing
/// is legal. `pass` is true when there is nothing to choose: an empty
/// hand, nothing beats the trick, or the partner-Tichu rule passes.
///
/// Going out is a hard rule too: when a turn plays the whole hand,
/// `turns` holds only the finishing turns.
({List<TichuTurn> turns, bool canPass, bool pass}) botTurnOptions(
  GameSnapshot snapshot,
  String playerId,
) {
  final hand = snapshot.hands[playerId] ?? const <Card>[];
  if (hand.isEmpty) return (turns: const [], canPass: true, pass: true);
  final deck = snapshot.deck;
  final canPass = LegalPlayGuard.canPass(deck: deck, hand: hand);
  // The move generator does not enforce the wish: only that is left.
  var turns = LegalPlayGuard.filterMoveGeneratorTurns(
    deck: deck,
    hand: hand,
    moveGeneratorTurns: generateLegalTurns(deck, hand),
  );
  if (turns.isEmpty) {
    // A lead always has a legal turn: the move generator is complete.
    if (!canPass) throw StateError('No legal turn and passing is illegal.');
    // Nothing beats the trick.
    return (turns: const [], canPass: true, pass: true);
  }

  var finishing = 0;
  for (var i = 0; i < turns.length; i++) {
    if (turns[i].cards.length == hand.length) finishing++;
  }
  if (finishing == 0) return (turns: turns, canPass: canPass, pass: false);
  if (holdBackForPartnerTichu(snapshot, playerId)) {
    // Never go out ahead of a partner who called Tichu (a quarter of the
    // former heuristic's failed Tichus were the caller's own partner
    // finishing first). When leading, play anything but the last cards.
    if (finishing == turns.length) {
      if (canPass) return (turns: const [], canPass: true, pass: true);
    } else {
      turns = [
        for (final turn in turns)
          if (turn.cards.length != hand.length) turn,
      ];
    }
  } else {
    return (
      turns: [
        for (final turn in turns)
          if (turn.cards.length == hand.length) turn,
      ],
      canPass: false,
      pass: false,
    );
  }
  return (turns: turns, canPass: canPass, pass: false);
}

/// The actions a decision-time search may choose among for [playerId]'s
/// turn (the same set the agent chooses from), or null when there is
/// nothing to search: a forced pass, or a finishing move (going out is a
/// hard rule).
({List<TichuTurn> turns, bool canPass})? searchableActions(
  GameSnapshot snapshot,
  String playerId,
) {
  final options = botTurnOptions(snapshot, playerId);
  if (options.pass) return null;
  final hand = snapshot.hands[playerId] ?? const <Card>[];
  if (options.turns.any((t) => t.cards.length == hand.length)) return null;
  return (turns: options.turns, canPass: options.canPass);
}

/// [playerId]'s partner has called (Grand) Tichu, has cards left and
/// nobody is out yet: the bot must not go out first.
bool holdBackForPartnerTichu(GameSnapshot snapshot, String playerId) {
  if (snapshot.scoreState.finishOrder.isNotEmpty) return false;
  if (!partnerCalledTichu(snapshot, playerId)) return false;
  final partnerId = TableRelationships(snapshot, playerId).partnerId;
  return (snapshot.hands[partnerId] ?? const <Card>[]).isNotEmpty;
}

/// [playerId]'s partner has called Tichu or Grand Tichu (then the bot
/// calls neither).
bool partnerCalledTichu(GameSnapshot snapshot, String playerId) {
  if (snapshot.scoreState.tichuCalls.isEmpty) return false;
  final partnerId = TableRelationships(snapshot, playerId).partnerId;
  if (partnerId == null) return false;
  return (snapshot.scoreState.tichuCalls[partnerId] ?? TichuCall.none) !=
      TichuCall.none;
}

/// [playerId] may still call Tichu: no call yet and no card played yet
/// this round.
bool canStillCallTichu(GameSnapshot snapshot, String playerId) =>
    (snapshot.canCallTichuByPlayer[playerId] ?? false) &&
    (snapshot.scoreState.tichuCalls[playerId] ?? TichuCall.none) ==
        TichuCall.none;
