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
  /// part of the suggested play at [suggested]: the tapped card replaces the
  /// suggestion instead of being added to it.
  ///
  /// A suggested single, pair or triple becomes the same kind of play in the
  /// tapped card's rank (filled up with the Phoenix if the rank is short), so
  /// tapping a card of another pair switches to that pair. When that play
  /// cannot be made or played, and for any other suggestion, only the tapped
  /// card is selected.
  Set<int> retargetSuggestedSelection({
    required PlayerSnapshot snapshot,
    required List<Card> hand,
    required Set<int> suggested,
    required int tapped,
  }) {
    final tappedCard = hand[tapped];
    final suggestedCards = [for (final index in suggested) hand[index]];
    final size = suggestedCards.length;
    final faces = {
      for (final card in suggestedCards)
        if (card.face != CardFace.phoenix) card.face,
    };
    if (size < 2 ||
        size > 3 ||
        faces.length != 1 ||
        tappedCard.color == CardColor.special) {
      return {tapped};
    }

    final picked = <int>{tapped};
    for (var i = 0; i < hand.length && picked.length < size; i++) {
      if (hand[i].face == tappedCard.face) picked.add(i);
    }
    if (picked.length < size) {
      final phoenix = hand.indexWhere((card) => card.face == CardFace.phoenix);
      if (phoenix >= 0) picked.add(phoenix);
    }
    if (picked.length != size) return {tapped};

    final turn = resolveSelectedTurn(
      snapshot: snapshot,
      selectedCards: [for (final index in picked) hand[index]],
      hand: hand,
    );
    return turn == null ? {tapped} : picked;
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
