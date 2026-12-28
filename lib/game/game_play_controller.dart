import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/move_generator.dart';
import 'package:tichu/game/turn/rules.dart';
import 'package:tichu/game/turn/tichu_data.dart';

class GamePlayController {
  const GamePlayController();

  TichuTurn? resolveSelectedTurn({
    required PlayerSnapshot snapshot,
    required List<Card> selectedCards,
    required List<Card> hand,
  }) => legalTurn(snapshot.deck, getTurn(selectedCards), Hand(hand));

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
      final turn = legalTurn(snapshot.deck, getTurn(cards), Hand(hand));
      if (turn?.type == TurnType.fullHouse) readings.add(turn!);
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
    return generateLegalTurns(snapshot.deck, Hand(hand)).firstOrNull?.cards;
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
    return mayPass(
      snapshot.deck,
      generateLegalTurns(snapshot.deck, Hand(hand)),
    );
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

    return legalTurn(snapshot.deck, getTurn(hand), Hand(hand)) != null;
  }

  /// Whether the given turn contains Mah Jong and thus requires a wish input.
  bool requiresWishInput(TichuTurn turn) => turn.hand.hasMahJong;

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
    if (snapshot.deck.isLead ||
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
    for (final turn in generateLegalTurns(
      snapshot.deck,
      Hand(hand),
      everySuit: true,
    )) {
      if (turn.type != trick) continue;
      final indices = cardIndicesInHand(hand, turn.cards);
      if (indices.length != turn.length || !indices.contains(tapped)) {
        continue;
      }
      final cards = [for (final index in indices) hand[index]];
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
        if (!used.contains(i) && sameCard(hand[i], card)) {
          indices.add(i);
          used.add(i);
          break;
        }
      }
    }
    return indices;
  }

  /// Returns the first bomb in [hand] that can beat the current [deck], or
  /// `null` if none exists.
  TichuTurn? firstPlayableBomb(DeckState deck, List<Card> hand) =>
      generateLegalTurns(
        deck,
        Hand(hand),
      ).where((turn) => turn.type == TurnType.bomb).firstOrNull;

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
