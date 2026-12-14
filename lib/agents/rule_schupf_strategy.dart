import 'package:tichu/agents/partner_convention.dart';
import 'package:tichu/agents/schupf_strategy.dart';
import 'package:tichu/agents/table_relationships.dart';
import 'package:tichu/agents/tichu_call_strategy.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/utils/bomb_utils.dart';

/// A hand-written schupf (no net) that follows tichuengine.com's
/// conventions, so a partner bot can read the pass
/// ([PartnerConvention.twoHighCardsOdd], `conventionAccept`):
///
/// - **Opponents** get the two lowest normal cards (2 to K, never a high
///   card, the Mah Jong or a card of a bomb); among equal ranks a rank held
///   once goes first. If an opponent called (Grand) Tichu and the partner
///   did not, that opponent gets the Dog instead of the higher one.
/// - **Odd Left**: the lowest odd card goes left and the lowest even card
///   right (normal cards up to [parityMaxRank], not of a bomb). Both
///   partners do this, so an opponent gets an odd card from one and an
///   even card from the other, never the same rank twice. Without an odd
///   or an even card up to that rank, the two lowest cards go, the odd one
///   (or the lower) left.
/// - **Partner**, 2+HC Odd (high cards: Aces, Phoenix, Dragon):
///   - exactly one high card: pass it;
///   - none: pass the highest even card (Q, 10, 8, ...);
///   - two or more: pass an odd card (K, J, 9, ..., 3, the Mah Jong or
///     the Dog): the highest one, or, with a hand that goes out first
///     (a Tichu call or a hand the call heuristic would call), the Dog or
///     the lowest one.
/// - Off while the team has a Grand Tichu call: a partner who called gets
///   the strongest card, a caller passes a low card. Off too for a human
///   partner, who does not read the promise: the highest normal card, or
///   a low card with a hand that goes out first.
///
/// When no card keeps the promise (e.g. no even card), the pass breaks it
/// (rare). The partner's search notices only a broken upper bound (more
/// high cards played than "zero" or "one" allows), so it reads a broken
/// "two or more" for the whole round.
class RuleSchupfStrategy implements SchupfStrategy {
  /// The call thresholds that decide whether the hand goes out first.
  final DefaultTichuCallStrategy calls;

  const RuleSchupfStrategy({this.calls = const DefaultTichuCallStrategy()});

  /// The convention the pass keeps (for the partner's search).
  static const PartnerConvention convention = PartnerConvention.twoHighCardsOdd;

  @override
  Future<SchupfAction> selectSchupfCards(
    GameSnapshot snapshot,
    String playerId,
  ) async {
    final hand = List<Card>.of(snapshot.hands[playerId] ?? const <Card>[]);
    if (hand.length < 3) {
      throw StateError('Not enough cards to schupf.');
    }
    final table = TableRelationships(snapshot, playerId);
    final seat = table.mySeat;
    String idAt(int offset) =>
        snapshot.players.firstWhere((p) => p.seat == (seat + offset) % 4).id;
    final leftId = idAt(1);
    final partner = snapshot.players.firstWhere(
      (p) => p.seat == (seat + 2) % 4,
    );
    final rightId = idAt(3);
    final tichuCalls = snapshot.scoreState.tichuCalls;
    TichuCall call(String id) => tichuCalls[id] ?? TichuCall.none;

    final bombCards = <Card>{
      for (final bomb in getBombs(List<Card>.of(hand))) ...bomb.cards,
    };
    final remaining = List<Card>.of(hand);

    // The Dog to an opponent who called, unless the partner called too.
    Card? dogTo;
    String? dogTarget;
    final dog = remaining.where((c) => c.face == CardFace.dog).firstOrNull;
    if (dog != null && call(partner.id) == TichuCall.none) {
      for (final id in [leftId, rightId]) {
        if (call(id) != TichuCall.none) {
          dogTo = dog;
          dogTarget = id;
          remaining.remove(dog);
          break;
        }
      }
    }

    final toPartner = _partnerCard(
      hand: hand,
      remaining: remaining,
      bombCards: bombCards,
      ownCall: call(playerId),
      partnerCall: call(partner.id),
      partnerReads: partner.type == PlayerType.automated,
    );
    remaining.remove(toPartner);

    final Card toLeft;
    final Card toRight;
    if (dogTo != null) {
      final junk = _lowestNormal(remaining, bombCards, 1).single;
      (toLeft, toRight) = dogTarget == leftId ? (dogTo, junk) : (junk, dogTo);
    } else {
      (toLeft, toRight) =
          _byParity(remaining, bombCards) ??
          oddLeft(
            _lowestNormal(remaining, bombCards, 2)[0],
            _lowestNormal(remaining, bombCards, 2)[1],
          );
    }
    return SchupfAction(
      playerId: playerId,
      toLeft: toLeft,
      toPartner: toPartner,
      toRight: toRight,
    );
  }

  /// The highest rank passed to keep Odd Left's parity: a lower card of
  /// the wrong parity is not worth keeping a Jack or more.
  static const parityMaxRank = 10;

  /// Odd Left by parity: (the lowest odd card, the lowest even card) of
  /// [cards]' normal cards up to [parityMaxRank] not of a bomb (a rank held
  /// once first), or null when one parity has none.
  static (Card, Card)? _byParity(List<Card> cards, Set<Card> bombCards) {
    final candidates = _lowestNormal(cards, bombCards, cards.length).where(
      (c) => _isNormal(c) && !bombCards.contains(c) && c.value <= parityMaxRank,
    );
    final odd = candidates.where(PartnerConvention.isOdd).firstOrNull;
    final even = candidates
        .where((c) => !PartnerConvention.isOdd(c))
        .firstOrNull;
    return odd == null || even == null ? null : (odd, even);
  }

  /// Opponent convention Odd Left for the opponent cards [a] and [b]:
  /// (left, right), the smallest odd card left, the smallest even card
  /// right.
  static (Card, Card) oddLeft(Card a, Card b) {
    final (low, high) = a.value <= b.value ? (a, b) : (b, a);
    // Both odd: the lower one left; both even: the lower one right; one
    // of each: the odd one left. In every case that is decided by the lower
    // card's parity.
    return PartnerConvention.isOdd(low) ? (low, high) : (high, low);
  }

  Card _partnerCard({
    required List<Card> hand,
    required List<Card> remaining,
    required Set<Card> bombCards,
    required TichuCall ownCall,
    required TichuCall partnerCall,
    required bool partnerReads,
  }) {
    final normal = [
      for (final c in remaining)
        if (_isNormal(c)) c,
    ]..sort((a, b) => a.value.compareTo(b.value));
    final safe = [
      for (final c in normal)
        if (!bombCards.contains(c)) c,
    ];
    // Normal cards, low to high, not of a bomb if possible.
    final pool = safe.isEmpty ? normal : safe;
    // The weakest card that leaves the two lowest for the opponents.
    final low = pool.length > 2
        ? pool[2]
        : (remaining.toList()
                ..sort((a, b) => _strength(a).compareTo(_strength(b))))
              .first;
    final goingOut = ownCall != TichuCall.none || calls.isTichuHand(hand);

    if (partnerCall == TichuCall.grandTichu) {
      return remaining.reduce((a, b) => _strength(b) > _strength(a) ? b : a);
    }
    // The caller keeps the strength.
    if (ownCall == TichuCall.grandTichu) return low;
    if (!partnerReads) return goingOut ? low : pool.lastOrNull ?? low;

    final high = [
      for (final c in remaining)
        if (PartnerConvention.isHighCard(c)) c,
    ];
    if (high.length == 1) return high.single;
    if (high.isEmpty) {
      bool even(Card c) => !PartnerConvention.isOdd(c);
      return pool.where(even).lastOrNull ??
          normal.where(even).lastOrNull ??
          pool.lastOrNull ??
          low;
    }
    // Two or more high cards: an odd card.
    final odd = pool.where(PartnerConvention.isOdd).toList();
    final mahJong = remaining
        .where((c) => c.face == CardFace.mahJong)
        .firstOrNull;
    final dog = remaining.where((c) => c.face == CardFace.dog).firstOrNull;
    final ordered = goingOut
        ? [?dog, ...odd, ?mahJong]
        : [...odd.reversed, ?mahJong, ?dog];
    if (ordered.isNotEmpty) return ordered.first;
    final anyOdd = normal.where(PartnerConvention.isOdd).toList();
    if (anyOdd.isNotEmpty) return goingOut ? anyOdd.first : anyOdd.last;
    return low;
  }

  /// The [count] lowest normal cards of [cards] for the opponents: not of
  /// a bomb if possible, a rank held once before one held more often.
  static List<Card> _lowestNormal(
    List<Card> cards,
    Set<Card> bombCards,
    int count,
  ) {
    int held(Card c) => cards.where((o) => o.face == c.face).length;
    int byRank(Card a, Card b) {
      final v = a.value.compareTo(b.value);
      if (v != 0) return v;
      return held(a).compareTo(held(b));
    }

    final normal = [
      for (final c in cards)
        if (_isNormal(c)) c,
    ];
    final safe = [
      for (final c in normal)
        if (!bombCards.contains(c)) c,
    ]..sort(byRank);
    final rest = [
      for (final c in normal)
        if (bombCards.contains(c)) c,
    ]..sort(byRank);
    // Then the low specials (the Dog, the Mah Jong), never a high card.
    final low = [
      for (final c in cards)
        if (c.face == CardFace.dog || c.face == CardFace.mahJong) c,
    ];
    final order = [...safe, ...rest, ...low];
    if (order.length < count) {
      // Only high cards left (a hand of specials and Aces).
      order.addAll(
        cards.where(PartnerConvention.isHighCard).toList()
          ..sort((a, b) => _strength(a).compareTo(_strength(b))),
      );
    }
    return order.take(count).toList();
  }

  static bool _isNormal(Card c) =>
      c.face != CardFace.dog &&
      c.face != CardFace.mahJong &&
      !PartnerConvention.isHighCard(c);

  /// Card strength for passing: Dog < Mah Jong < 2 .. A < Phoenix < Dragon.
  static int _strength(Card c) => switch (c.face) {
    CardFace.dog => 0,
    CardFace.mahJong => 1,
    CardFace.phoenix => 15,
    CardFace.dragon => 16,
    _ => c.value.toInt(),
  };
}
