import 'package:tichu/agents/hand_plays.dart';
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
/// - **Left and right** by Aaron Fuegi's opponent convention
///   (scv.bu.edu/~aarondf/Games/Tichu/tichu_pass.txt): of the two opponent
///   cards, the one farther right in 3 5 7 9 J K A Q 10 8 6 4 2 goes to the
///   right opponent (an odd and an even card: the even one, Jacks and Kings
///   odd, Aces and Queens even; two even cards: the lower; two odd cards:
///   the higher), and of a split pair the card of the alphabetically later
///   suit (Red, Green, Blue, Black). With both partners doing this they pass
///   one opponent the same card less often (9.4 % against 15.4 % at random,
///   by Fuegi's count).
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
/// - A hand that goes out first keeps the 11 cards that need the fewest
///   plays ([HandPlays]): of the passes that keep the rules above in kind
///   (the partner card keeps the promise; no high card, Mah Jong or bomb
///   card to an opponent, the Dog allowed), the one with the fewest
///   plays and singles left, then the weakest cards. As the fixed choice
///   above, such a caller kept a hand of 5.0 plays where TichuBot's
///   callers kept 4.4 (the same deals), and made 57 % of its calls
///   against TichuBot's 74 %.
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

    final ownCall = call(playerId);
    final partnerCall = call(partner.id);
    final goingOut =
        partnerCall != TichuCall.grandTichu &&
        (ownCall != TichuCall.none || calls.isTichuHand(hand));
    if (goingOut) {
      final keepsPromise =
          partner.type == PlayerType.automated &&
          convention.appliesTo(ownCall, partnerCall);
      final plan = _fewestPlaysPass(
        hand: hand,
        remaining: remaining,
        bombCards: bombCards,
        opponentCards: dogTo == null ? 2 : 1,
        partnerOk: (card, opponents) => keepsPromise
            ? convention.conforms(hand, card, toOpponents: opponents)
            : !PartnerConvention.isHighCard(card),
        given: [?dogTo],
      );
      if (plan != null) {
        final (toPartner, junk) = plan;
        final (toLeft, toRight) = dogTo == null
            ? leftRight(junk[0], junk[1])
            : dogTarget == leftId
            ? (dogTo, junk.single)
            : (junk.single, dogTo);
        return SchupfAction(
          playerId: playerId,
          toLeft: toLeft,
          toPartner: toPartner,
          toRight: toRight,
        );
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

    final junk = _lowestNormal(remaining, bombCards, dogTo == null ? 2 : 1);
    final Card toLeft;
    final Card toRight;
    if (dogTo != null) {
      (toLeft, toRight) = dogTarget == leftId
          ? (dogTo, junk.single)
          : (junk.single, dogTo);
    } else {
      (toLeft, toRight) = leftRight(junk[0], junk[1]);
    }
    return SchupfAction(
      playerId: playerId,
      toLeft: toLeft,
      toPartner: toPartner,
      toRight: toRight,
    );
  }

  /// Fuegi's rank order: the card of the two farther right goes to the
  /// right opponent. The Dog and the Mah Jong (passed only from a hand of
  /// specials) count as farther left than all.
  static const List<CardFace> passOrder = [
    CardFace.three,
    CardFace.five,
    CardFace.seven,
    CardFace.nine,
    CardFace.jack,
    CardFace.king,
    CardFace.ace,
    CardFace.queen,
    CardFace.ten,
    CardFace.eight,
    CardFace.six,
    CardFace.four,
    CardFace.two,
  ];

  /// Fuegi's split-pair order: the later suit alphabetically goes right.
  static const List<CardColor> _suitOrder = [
    CardColor.black,
    CardColor.blue,
    CardColor.green,
    CardColor.red,
  ];

  /// The opponent cards [a] and [b] as (left, right) by [passOrder]; a
  /// split pair by suit.
  static (Card, Card) leftRight(Card a, Card b) {
    int place(Card c) => passOrder.indexOf(c.face);
    final byRank = place(a).compareTo(place(b));
    final aRight = byRank != 0
        ? byRank > 0
        : _suitOrder.indexOf(a.color) > _suitOrder.indexOf(b.color);
    return aRight ? (b, a) : (a, b);
  }

  /// For a hand that goes out first: the partner card (one [partnerOk]
  /// accepts, not of a bomb) and the [opponentCards] opponent cards (normal cards not of
  /// a bomb, or the Dog) that leave the fewest plays, then the fewest
  /// singles, then give the weakest cards; null when there are not enough
  /// such cards. [given] is passed already.
  static (Card, List<Card>)? _fewestPlaysPass({
    required List<Card> hand,
    required List<Card> remaining,
    required Set<Card> bombCards,
    required int opponentCards,
    required bool Function(Card card, List<Card> opponents) partnerOk,
    required List<Card> given,
  }) {
    final forOpponents = [
      for (final c in remaining)
        if (c.face == CardFace.dog || (_isNormal(c) && !bombCards.contains(c)))
          c,
    ];
    (Card, List<Card>)? best;
    List<int>? bestKey;
    void consider(Card partner, List<Card> opponents) {
      if (!partnerOk(partner, opponents)) return;
      final gone = {partner, ...opponents, ...given};
      final [plays, singles] = HandPlays.of([
        for (final c in hand)
          if (!gone.contains(c)) c,
      ]);
      final strength = [
        partner,
        ...opponents,
      ].fold(0, (sum, c) => sum + _strength(c));
      final key = [plays, singles, strength];
      if (bestKey == null || _lexLess(key, bestKey!)) {
        best = (partner, opponents);
        bestKey = key;
      }
    }

    for (final partner in remaining) {
      if (bombCards.contains(partner)) continue;
      final rest = [
        for (final c in forOpponents)
          if (c != partner) c,
      ];
      if (opponentCards == 1) {
        for (final a in rest) {
          consider(partner, [a]);
        }
      } else {
        for (var i = 0; i < rest.length; i++) {
          for (var j = i + 1; j < rest.length; j++) {
            consider(partner, [rest[i], rest[j]]);
          }
        }
      }
    }
    return best;
  }

  static bool _lexLess(List<int> a, List<int> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return a[i] < b[i];
    }
    return false;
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
