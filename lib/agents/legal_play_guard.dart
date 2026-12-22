import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/turn_handler.dart';
import 'package:tichu/game/turn/utils/engine/hand_utils.dart';
import 'package:tichu/game/turn/wish_logic.dart';

class LegalPlayGuard {
  const LegalPlayGuard._();

  /// Filter for turns produced by `generateLegalTurns`: only the wish
  /// enforcement check (`mahJong`) is left, which the move generator does
  /// not apply.
  static List<TichuTurn> filterMoveGeneratorTurns({
    required DeckState deck,
    required List<Card> hand,
    required List<TichuTurn> moveGeneratorTurns,
  }) {
    if (moveGeneratorTurns.isEmpty) return moveGeneratorTurns;
    // Wish enforcement only matters when there is an active wish on the deck.
    // mahJong() returns false when there's no active wish, regardless of the
    // turn — so when the deck has no wish we can skip the per-turn check.
    final wish = deck.wish;
    if (wish == CardFace.none || !hand.any((c) => c.face == wish)) {
      return moveGeneratorTurns;
    }
    // [mahJong] per turn, with its turn-independent part (whether the hand
    // can play the wish at all) computed once.
    bool? canPlay;
    return [
      for (final turn in moveGeneratorTurns)
        if (turn.cards.any((c) => c.face == wish) ||
            !(canPlay ??= canPlayWish(deck, hand)))
          turn,
    ];
  }

  /// Whether [turn], which came from outside (an external bot), is legal:
  /// held, a real combination, obeying the wish and beating the trick.
  static bool isStrictlyLegalTurn({
    required DeckState deck,
    required List<Card> hand,
    required TichuTurn turn,
  }) {
    if (turn.cards.isEmpty) {
      return false;
    }
    if (!handContainsAll(hand, turn.cards)) {
      return false;
    }

    late final TichuTurn normalized;
    try {
      normalized = getTurn(List<Card>.from(turn.cards));
    } on Exception {
      return false;
    }

    if (normalized.type == TurnType.none) {
      return false;
    }
    if (mahJong(deck, normalized, hand)) {
      return false;
    }

    return validTurn(deck.turn, normalized);
  }

  static bool canPass({required DeckState deck, required List<Card> hand}) {
    if (deck.turn.type == TurnType.empty || deck.turn.type == TurnType.none) {
      return false;
    }
    return !mahJong(deck, TichuTurn(TurnType.none, const []), hand);
  }
}
