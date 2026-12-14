import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/wish_logic.dart';
import 'package:tichu/game/turn_rules_adapter.dart';

class GamePlayController {
  final TurnRulesAdapter _turnRules;

  GamePlayController({TurnRulesAdapter? turnRules})
    : _turnRules = turnRules ?? TurnRulesAdapter();

  TichuTurn? resolveSelectedTurn({
    required PlayerSnapshot snapshot,
    required List<Card> selectedCards,
    required List<Card> hand,
  }) {
    if (selectedCards.isEmpty) {
      return null;
    }

    final selectedTurn = _turnRules.detectTurn(selectedCards);
    if (selectedTurn == TichuTurn.invalid()) {
      return null;
    }

    final updated = _turnRules.tryApplyTurn(
      snapshot.deck,
      selectedCards,
      CardFace.none,
      hand: hand,
    );
    if (updated.turn == TichuTurn.invalid()) {
      return null;
    }

    return selectedTurn;
  }

  /// The plays [selectedCards] make when they are two pairs and the
  /// Phoenix, which joins either pair (K K 5 5 + Phoenix: K K K 5 5 or
  /// 5 5 5 K K), as far as they can be played now, the higher one first.
  /// Empty for any other selection; one play when only one can be played.
  List<TichuTurn> fullHouseReadings({
    required PlayerSnapshot snapshot,
    required List<Card> selectedCards,
    required List<Card> hand,
  }) {
    if (selectedCards.length != 5) return const [];
    final phoenix = selectedCards
        .where((card) => card.face == CardFace.phoenix)
        .length;
    final others = [
      for (final card in selectedCards)
        if (card.face != CardFace.phoenix) card,
    ];
    final values = others.map((card) => card.value).toSet();
    if (phoenix != 1 ||
        values.length != 2 ||
        values.any((v) => others.where((c) => c.value == v).length != 2)) {
      return const [];
    }
    final readings = <TichuTurn>[];
    for (final value in values.toList()..sort((a, b) => b.compareTo(a))) {
      final cards = [...others, Card.phoenix(value)];
      final turn = _turnRules.detectTurn(cards);
      if (turn.type != TurnType.fullHouse) continue;
      final updated = _turnRules.tryApplyTurn(
        snapshot.deck,
        cards,
        CardFace.none,
        hand: hand,
      );
      if (updated.turn != TichuTurn.invalid()) readings.add(turn);
    }
    return readings;
  }

  bool canPlaySelected({
    required PlayerSnapshot snapshot,
    required String humanId,
    required List<Card> hand,
    required List<Card> selectedCards,
    required bool schupfAckPending,
  }) {
    if (!_isPlayTurnForHuman(snapshot, humanId, schupfAckPending)) {
      return false;
    }
    if (selectedCards.isEmpty) {
      return false;
    }
    return resolveSelectedTurn(
          snapshot: snapshot,
          selectedCards: selectedCards,
          hand: hand,
        ) !=
        null;
  }

  bool canPlayAny({
    required PlayerSnapshot snapshot,
    required String humanId,
    required List<Card> hand,
    required bool schupfAckPending,
  }) =>
      firstPlayable(
        snapshot: snapshot,
        humanId: humanId,
        hand: hand,
        schupfAckPending: schupfAckPending,
      ) !=
      null;

  /// The first legal play in [hand], or null (see [canPlayAny]).
  List<Card>? firstPlayable({
    required PlayerSnapshot snapshot,
    required String humanId,
    required List<Card> hand,
    required bool schupfAckPending,
  }) {
    if (!_isPlayTurnForHuman(snapshot, humanId, schupfAckPending)) {
      return null;
    }
    for (final turn in _turnRules.legalTurns(snapshot.deck, hand)) {
      final updated = _turnRules.tryApplyTurn(
        snapshot.deck,
        turn.cards,
        CardFace.none,
        hand: hand,
      );
      if (updated.turn != TichuTurn.invalid()) return turn.cards;
    }
    return null;
  }

  bool canPass({
    required PlayerSnapshot snapshot,
    required String humanId,
    required List<Card> hand,
    required bool schupfAckPending,
  }) {
    if (!_isPlayTurnForHuman(snapshot, humanId, schupfAckPending)) {
      return false;
    }

    final deckType = snapshot.deck.turn.type;
    if (deckType == TurnType.empty || deckType == TurnType.none) {
      return false;
    }

    if (mahJong(snapshot.deck, TichuTurn(TurnType.none, const []), hand)) {
      return false;
    }

    return true;
  }

  bool shouldAutoSelectFinisher({
    required PlayerSnapshot snapshot,
    required String humanId,
    required List<Card> hand,
    required bool schupfAckPending,
    required bool hasSelectedCards,
  }) {
    if (!_isPlayTurnForHuman(snapshot, humanId, schupfAckPending)) {
      return false;
    }
    if (hasSelectedCards) return false;
    if (hand.isEmpty) return false;

    final updated = _turnRules.tryApplyTurn(
      snapshot.deck,
      hand,
      CardFace.none,
      hand: hand,
    );
    return updated.turn != TichuTurn.invalid();
  }

  /// Whether the given turn contains Mah Jong and thus requires a wish input.
  bool requiresWishInput(TichuTurn turn) =>
      turn.cards.any((card) => card.face == CardFace.mahJong);

  /// The selection after the player taps the card at [tapped], which is not
  /// selected yet.
  ///
  /// While the player follows a trick, a tap on an empty selection, or on a
  /// selection that is already a play that beats the trick (such as a
  /// suggested play), selects the best play of the trick's kind that holds
  /// the tapped card: tapping a card of another pair switches to that pair,
  /// a card above the selected straight slides the straight up, and so on.
  /// Plays without the Phoenix come first, then the lowest, then the one that
  /// keeps most of the selection. Without such a play only the tapped card is
  /// selected. A tap on a card of the rank the selection consists of adds it
  /// instead, so a bomb can still be picked card by card; so does any tap
  /// when leading, or while the selection is not yet a play.
  Set<int> selectionAfterTap({
    required PlayerSnapshot snapshot,
    required String humanId,
    required List<Card> hand,
    required Set<int> selected,
    required int tapped,
    required bool schupfAckPending,
  }) {
    final added = {...selected, tapped};
    final trick = snapshot.deck.turn.type;
    final following =
        trick != TurnType.none &&
        trick != TurnType.empty &&
        trick != TurnType.dog;
    if (!following ||
        !_isPlayTurnForHuman(snapshot, humanId, schupfAckPending)) {
      return added;
    }
    if (selected.isNotEmpty) {
      final current = resolveSelectedTurn(
        snapshot: snapshot,
        selectedCards: [for (final index in selected) hand[index]],
        hand: hand,
      );
      if (current == null) return added;
      final face = hand[tapped].face;
      if (selected.every((index) => hand[index].face == face)) return added;
    }

    Set<int>? best;
    late int bestPhoenixes;
    late double bestValue;
    late int bestKept;
    for (final turn in _turnRules.legalTurns(snapshot.deck, hand)) {
      if (turn.type != trick) continue;
      final indices = cardIndicesInHand(hand, turn.cards);
      if (indices.length != turn.cards.length || !indices.contains(tapped)) {
        continue;
      }
      final cards = [for (final index in indices) hand[index]];
      final applied = _turnRules.tryApplyTurn(
        snapshot.deck,
        cards,
        CardFace.none,
        hand: hand,
      );
      if (applied.turn == TichuTurn.invalid()) continue;
      final phoenixes = cards
          .where((card) => card.face == CardFace.phoenix)
          .length;
      final kept = indices.intersection(selected).length;
      final better =
          best == null ||
          phoenixes < bestPhoenixes ||
          (phoenixes == bestPhoenixes &&
              (turn.value < bestValue ||
                  (turn.value == bestValue && kept > bestKept)));
      if (better) {
        best = indices;
        bestPhoenixes = phoenixes;
        bestValue = turn.value;
        bestKept = kept;
      }
    }
    return best ?? {tapped};
  }

  /// Maps cards to their hand indices (first match, no duplicates).
  Set<int> cardIndicesInHand(List<Card> hand, List<Card> cards) {
    final indices = <int>{};
    final used = <int>{};
    for (final card in cards) {
      for (var i = 0; i < hand.length; i++) {
        if (!used.contains(i) && _cardsMatchForSelection(hand[i], card)) {
          indices.add(i);
          used.add(i);
          break;
        }
      }
    }
    return indices;
  }

  bool _cardsMatchForSelection(Card handCard, Card selectedCard) {
    if (handCard == selectedCard) {
      return true;
    }

    // Suggested phoenix singles carry a dynamic play value, while the hand
    // stores phoenix at its base value. Match them by identity, not value.
    return handCard.face == CardFace.phoenix &&
        selectedCard.face == CardFace.phoenix;
  }

  /// Returns the first bomb in [hand] that can beat the current [deck], or
  /// `null` if none exists.
  TichuTurn? firstPlayableBomb(DeckState deck, List<Card> hand) =>
      _turnRules.firstPlayableBomb(deck, hand);

  bool _isPlayTurnForHuman(
    PlayerSnapshot snapshot,
    String humanId,
    bool schupfAckPending,
  ) {
    if (snapshot.phase != GamePhase.play) return false;
    if (snapshot.pendingDragonGiveBy == humanId) return false;
    if (snapshot.currentPlayerId != humanId) return false;
    if (snapshot.schupfReceipts.isNotEmpty) return false;
    if (schupfAckPending) return false;
    return true;
  }
}
