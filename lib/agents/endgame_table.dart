import 'dart:math';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// Exact solver of the one-on-one endgame, a table of solved positions
/// filled by dynamic programming.
///
/// **Setting.** Two players are out, one of each team: F went out first, S
/// second. F's partner T and S's partner C play on. The round ends when T
/// or C plays their last card; that player takes the trick on the table,
/// the other one (last) gives their hand to the opponents and their tricks
/// to F (`ScoreTracker._computeNormalCardPoints`). Every Tichu call is
/// decided (F's), double victories are impossible, so the card points (100
/// in all) are the only thing left to play for, and maximising them is the
/// same as maximising the chance to win the match (a deterministic game
/// keeps its optimal moves under any increasing transform of the payoff).
///
/// **The payoff.** Let W be the points F's team still gains (its final card
/// points minus what F and T hold now):
///
///   * T goes out first: C is last, C's tricks and hand go to F's team, so
///     F's team ends with everything but S's tricks: W = the trick T takes
///     + C's tricks so far (bC) + the points in C's hand.
///   * C goes out first: T is last, T's tricks go to F (same team), T's hand
///     to C's team: W = 0 (plus the trick if C goes out with the Dragon,
///     which C must give to T or F).
///   * A trick taken before: by T (or given to T or F): W gains its
///     points; by C: bC gains them; by S: nobody of F's team.
///
/// So a position is worth `W` given only the two hands, who leads, bC and
/// the wish: that is the table's key, nothing else of the history matters.
///
/// **Dragon gift.** T gives a Dragon trick to C, never to S: if T goes out
/// first C's tricks come back to F's team, otherwise C keeps them as S
/// would. C may give it to T or F: either way it is F's team's (C going out
/// first leaves T's tricks with F). The gift is therefore no decision (the
/// engine minimax of the tests tries both targets).
///
/// **The moves.** Every subset of a hand is classified by the rules
/// ([_plays]): every combination it makes, the Phoenix standing for
/// every rank 2..A it can take (both readings of two pairs and a Phoenix),
/// straight flushes as bombs. A player beats the trick with the same kind
/// and length but higher, or a bomb (a higher bomb on a bomb), or passes;
/// a pass ends the trick (the holder is the only other player), a lead must
/// play. Moves with the same cards and reading lead to the same position
/// and are merged.
///
/// **The recursion.** Fail-soft alpha-beta over the moves, through the
/// tricks and across them: a lead position is searched with the window its
/// caller has, and the table keeps the bounds each search proved on its
/// value (a result at or below the window is an upper bound, at or above a
/// lower bound, inside it the value); a later visit returns at once when
/// the bounds settle it for its window, else searches the window narrowed
/// by them. Every lead position has fewer cards than the one before (the
/// leader plays at least one card), so the recursion is well founded, and
/// by induction on the cards left every stored bound holds. [solve]
/// searches every root action with a full window (exact values); [best]
/// searches them with alpha-beta too, the preferred one first.
///
/// **Suits.** A hand from which no straight flush can be made keeps it so
/// (cards only leave), and then its cards of one rank are interchangeable
/// under every rule: below the root the search plays them in hand order
/// ([_Play.below]), one of each set of plays that differ only in suits.
/// The tests check the values against a plain minimax on the engine (every
/// action, both Dragon targets, no table) and the combinations against the
/// engine's classifier for every subset of sample hands.
///
/// **The wish.** Playing the Mah Jong (alone or in a straight) sets a wish
/// for any rank or none; a player holding a natural card of the wished
/// rank who can play it in a combination that beats the trick (a lead: any
/// combination) must, and may not pass; playing a natural card of the rank
/// ends the wish (the Phoenix standing for it does not). A wish only
/// matters while one of the two hands holds a natural card of its rank:
/// otherwise it is the same as none, so the key holds it normalised that
/// way, and the Mah Jong's options are none and the ranks still held.
///
/// **Preconditions** ([applies]): no bomb out of turn (bots are never
/// offered one, see `AgentDecisions.next`; a human opponent with a bomb is
/// not covered).
class EndgameTable {
  /// At most this many cards in the two hands together. The key packs
  /// both hands, who leads, bC and the wish into an integer below 2^53
  /// (exact on the web too).
  final int maxCards;

  /// Positions solved before giving up (the search then returns null).
  final int nodeBudget;

  /// Lead positions in the table and trick nodes visited in the last
  /// [solve].
  int positions = 0;
  int nodes = 0;

  EndgameTable({this.maxCards = 20, this.nodeBudget = 50000000})
    : assert(maxCards <= 23, 'the key must stay below 2^53');

  /// Whether [state] is a one-on-one endgame this table solves exactly, with
  /// [playerId] to play.
  static bool applies(
    GameEngineState state,
    String playerId, {
    int maxCards = 20,
  }) {
    if (state.phase != GamePhase.play) return false;
    if (state.scoreTracker.state.roundComplete) return false;
    if (state.scoreTracker.state.finishOrder.length != 2) return false;
    final active = [
      for (final p in state.players)
        if (state.hands[p.id]?.isNotEmpty ?? false) p,
    ];
    if (active.length != 2) return false;
    if (active[0].seat % 2 == active[1].seat % 2) return false;
    var cards = 0;
    for (final p in active) {
      cards += state.hands[p.id]!.length;
    }
    if (cards > maxCards) return false;
    if (state.pendingDragonGiveBy != null) return false;
    if (state.players[state.currentPlayerIndex].id != playerId) return false;
    // A finished player's Dragon trick: that player's own gift decides.
    final holder = state.lastPlayedBy;
    if (holder != null &&
        state.finishedPlayers.contains(holder) &&
        _isDragonTop(state.deck.turn)) {
      return false;
    }
    return true;
  }

  static bool _isDragonTop(TichuTurn turn) =>
      turn.type == TurnType.single &&
      turn.cards.isNotEmpty &&
      turn.cards.first.face == CardFace.dragon;

  /// The Dragon gift of [playerId] once the first two players out were on
  /// different teams: to the opponent still holding cards (never worse, see
  /// the class comment; the argument needs only the scoring, so it holds
  /// whatever the hands, also when the giver just went out with the
  /// Dragon). Null when [playerId] has no Dragon trick to give or the round
  /// is not at that stage.
  static GiveDragonAction? dragonGift(GameEngineState state, String playerId) {
    if (state.pendingDragonGiveBy != playerId) return null;
    final order = state.scoreTracker.state.finishOrder;
    if (order.length < 2) return null;
    int seatOf(String id) => state.players.firstWhere((p) => p.id == id).seat;
    if (seatOf(order[0]) % 2 == seatOf(order[1]) % 2) return null;
    final holding = [
      for (final id in state.pendingDragonGiveTargets)
        if (state.hands[id]?.isNotEmpty ?? false) id,
    ];
    if (holding.length != 1) return null;
    return GiveDragonAction(playerId: playerId, targetPlayerId: holding.single);
  }

  /// Every legal action of [playerId] (to move in [state]): each
  /// combination its hand makes that beats the trick, and the pass when
  /// the trick is not empty. Combinations with the same cards and reading
  /// appear once.
  @visibleForTesting
  static List<GameAction> legalActions(GameEngineState state, String playerId) {
    final hand = state.hands[playerId]!;
    final top = _Top.of(state.deck.turn);
    final plays = _plays(hand);
    final wish = _wishRank(state.deck.wish);
    final full = (1 << hand.length) - 1;
    final must = _mustWish(plays, full, _rankMask(hand, wish), top, wish);
    return [
      for (final play in plays)
        if (top.beatenBy(play) && (!must || play.fulfils(wish)))
          if (play.mahJong)
            for (final w in _wishOptions) play.action(playerId, hand, top, w)
          else
            play.action(playerId, hand, top),
      if (!top.isLead && !must) PassAction(playerId: playerId),
    ];
  }

  /// The exact value of every legal action of [playerId] in [state]: its
  /// team's round points minus the opponents' (Tichu bonuses included).
  /// Null when the table does not apply or the search exceeds
  /// [nodeBudget].
  List<({GameAction action, int value})>? solve(
    GameEngineState state,
    String playerId,
  ) {
    if (!applies(state, playerId, maxCards: maxCards)) return null;
    final game = _Game.of(state, this);
    nodes = 0;
    try {
      return [
        for (final (action, search) in game.rootActions(playerId))
          (
            action: action,
            value: game.roundDiff(
              search(_minusInfinity, _plusInfinity),
              playerId,
            ),
          ),
      ];
    } on _BudgetExceeded {
      return null;
    } finally {
      positions = game.memo.size;
    }
  }

  /// The best action of [playerId] and its value (see [solve]); among
  /// actions of equal value [prefer] when it is one of them, else the
  /// first. Null as for [solve].
  ///
  /// Alpha-beta at the root: the [prefer] action is searched first with a
  /// full window, every other one only for whether it does strictly better
  /// than the best so far (its exact value when it does), so [solve]'s
  /// value of every action is not needed.
  ({GameAction action, int value})? best(
    GameEngineState state,
    String playerId, {
    bool Function(GameAction action)? prefer,
  }) {
    if (!applies(state, playerId, maxCards: maxCards)) return null;
    final game = _Game.of(state, this);
    nodes = 0;
    try {
      final actions = game.rootActions(playerId);
      final preferred = prefer == null
          ? -1
          : actions.indexWhere((a) => prefer(a.$1));
      if (preferred > 0) actions.insert(0, actions.removeAt(preferred));
      // W is F's team's: T maximises it, C minimises it.
      final maximise = playerId == game.tId;
      GameAction? bestAction;
      var bestW = 0;
      for (final (action, search) in actions) {
        if (bestAction == null) {
          bestW = search(_minusInfinity, _plusInfinity);
          bestAction = action;
          continue;
        }
        final w = maximise
            ? search(bestW, _plusInfinity)
            : search(_minusInfinity, bestW);
        if (maximise ? w > bestW : w < bestW) {
          bestW = w;
          bestAction = action;
        }
      }
      if (bestAction == null) return null;
      return (action: bestAction, value: game.roundDiff(bestW, playerId));
    } on _BudgetExceeded {
      return null;
    } finally {
      positions = game.memo.size;
    }
  }
}

class _BudgetExceeded implements Exception {}

/// The wishes the Mah Jong may set: none and every rank 2..A.
const List<CardFace> _wishOptions = [CardFace.none, ...CardFace.ranks];

/// The rank (2..14) of [wish], 0 for none.
int _wishRank(CardFace wish) =>
    wish == CardFace.none ? 0 : Card.getValue(wish).toInt();

/// The cards of [hand] (a mask) that are natural cards of [rank].
int _rankMask(List<Card> hand, int rank) {
  var mask = 0;
  if (rank == 0) return mask;
  for (var i = 0; i < hand.length; i++) {
    if (hand[i].face.isRank && hand[i].value.toInt() == rank) mask |= 1 << i;
  }
  return mask;
}

/// Whether the player holding [hand] (a mask over the cards of [plays])
/// must fulfil [wish] on [top]: it holds a natural card of the rank
/// ([wishCards], a mask) and a combination with one beats the trick.
bool _mustWish(List<_Play> plays, int hand, int wishCards, _Top top, int wish) {
  if (wish == 0 || hand & wishCards == 0) return false;
  for (final play in plays) {
    if (play.mask & hand == play.mask &&
        play.fulfils(wish) &&
        top.beatenBy(play)) {
      return true;
    }
  }
  return false;
}

/// Every combination of [hand] as the table reads it: the cards (the
/// Phoenix with the rank it stands for, alone with its value unset), kind,
/// and value (null for the Phoenix alone, whose value follows the trick).
@visibleForTesting
List<({List<Card> cards, TurnType kind, double? value})> combinationsOf(
  List<Card> hand,
) => [
  for (final play in _plays(hand))
    (
      cards: (play.action('', hand, null) as PlayTurnAction).cards,
      kind: play.kind,
      value: play.phoenixSingle ? null : play.value / 2,
    ),
];

// ---------------------------------------------------------------------------
// Plays
// ---------------------------------------------------------------------------

/// A combination of a hand: its cards (a mask over the hand's cards), kind,
/// length and value (twice the rank value: Phoenix singles are worth x.5).
final class _Play {
  final int mask;
  final TurnType kind;
  final int length;
  final int value;
  final int points;

  /// The rank the Phoenix stands for in a combination (0: none, or the
  /// Phoenix alone, whose value follows the trick).
  final int phoenixRank;
  final bool phoenixSingle;

  /// The ranks of its natural cards (bit r for rank r).
  final int ranks;

  /// Whether it holds the Mah Jong (and so sets the wish).
  final bool mahJong;

  /// Cards of the hand of the same rank as one of its cards, before that
  /// card in the hand and not played with it. The search plays a rank's
  /// cards in hand order: a hand that holds one of these must play it
  /// instead (the same position up to suits, see [_Game._canonical]).
  int below = 0;

  _Play(
    this.mask,
    this.kind,
    this.length,
    this.value,
    this.points, {
    this.phoenixRank = 0,
    this.phoenixSingle = false,
    this.ranks = 0,
    this.mahJong = false,
  });

  /// The trick it leaves to answer (not for the Phoenix alone, whose value
  /// follows the trick).
  late final _Top asTop = _Top(kind, length, value);

  bool get isBomb => kind == TurnType.bomb;

  /// Whether it plays a natural card of rank [wish] (not none).
  bool fulfils(int wish) => wish != 0 && ranks & (1 << wish) != 0;

  /// The play as an action on [top]: the Phoenix with the rank it stands
  /// for, alone with the value it takes on [top] as the move generator
  /// gives it (half a rank above the single, 1.5 on a lead); with no [top],
  /// alone as in the hand.
  GameAction action(
    String playerId,
    List<Card> hand,
    _Top? top, [
    CardFace wish = CardFace.none,
  ]) => PlayTurnAction(
    playerId: playerId,
    inputWish: wish,
    cards: [
      for (var i = 0; i < hand.length; i++)
        if (mask & (1 << i) != 0)
          if (hand[i].face == CardFace.phoenix && !phoenixSingle)
            Card.phoenix(phoenixRank.toDouble())
          else if (hand[i].face == CardFace.phoenix && top != null)
            Card.phoenix(top.valueOf(this) / 2)
          else
            hand[i],
    ],
  );
}

/// The trick a player answers: empty (a lead) or its top play.
final class _Top {
  /// TurnType.empty for a lead.
  final TurnType kind;
  final int length;
  final int value;

  const _Top(this.kind, this.length, this.value);

  static const lead = _Top(TurnType.empty, 0, 0);

  bool get isLead => kind == TurnType.empty;

  bool get isDragon => kind == TurnType.single && value == _dragonValue;

  /// The trick [turn] leaves to answer.
  factory _Top.of(TichuTurn turn) => switch (turn.type) {
    TurnType.empty || TurnType.none || TurnType.dog => lead,
    _ => _Top(turn.type, turn.cards.length, (turn.value * 2).round()),
  };

  /// The value [play] has on this trick (a Phoenix single: half a rank
  /// above a single, 1.5 on a lead).
  int valueOf(_Play play) => !play.phoenixSingle
      ? play.value
      : isLead
      ? 3
      : value + 1;

  bool beatenBy(_Play play) {
    if (isLead) return true;
    if (play.kind == TurnType.dog) return false;
    if (play.isBomb) return kind != TurnType.bomb || play.value > value;
    if (play.kind != kind || play.length != length) return false;
    if (play.phoenixSingle) return !isDragon;
    return play.value > value;
  }
}

const int _dragonValue = 50;

/// Bounds of the values (points, far beyond any score).
const int _minusInfinity = -1000000;
const int _plusInfinity = 1000000;

int _cardPoints(Card card) => switch (card.face) {
  CardFace.five => 5,
  CardFace.ten || CardFace.king => 10,
  CardFace.dragon => 25,
  CardFace.phoenix => -25,
  _ => 0,
};

/// Natural cards per rank (1..14) of the subset [_plays] looks at; scratch
/// space, used within one call.
final Int32List _counts = Int32List(15);

/// Every combination of [hand] (each subset with each reading).
List<_Play> _plays(List<Card> hand) {
  final out = <_Play>[];
  final n = hand.length;
  final counts = _counts;
  for (var mask = 1; mask < (1 << n); mask++) {
    counts.fillRange(0, 15, 0);
    var phoenix = false;
    var special = false;
    var mahJong = false;
    var rankBits = 0;
    var suitBits = 0;
    var count = 0;
    var points = 0;
    var first = -1;
    for (var i = 0; i < n; i++) {
      if (mask & (1 << i) == 0) continue;
      final card = hand[i];
      count++;
      if (first < 0) first = i;
      points += _cardPoints(card);
      if (card.face == CardFace.phoenix) {
        phoenix = true;
      } else if (card.face.isRank) {
        final rank = card.face.index;
        counts[rank]++;
        suitBits |= 1 << card.color.index;
        rankBits |= 1 << rank;
      } else if (card.face == CardFace.mahJong) {
        // Rank 1 in a straight, in no suit (never a straight flush).
        mahJong = true;
        counts[1]++;
      } else {
        special = true;
      }
    }
    if (count == 1) {
      final card = hand[first];
      out.add(switch (card.face) {
        CardFace.dog => _Play(mask, TurnType.dog, 1, 2, points),
        CardFace.dragon => _Play(
          mask,
          TurnType.single,
          1,
          _dragonValue,
          points,
        ),
        CardFace.phoenix => _Play(
          mask,
          TurnType.single,
          1,
          0,
          points,
          phoenixSingle: true,
        ),
        _ => _Play(
          mask,
          TurnType.single,
          1,
          2 * card.value.toInt(),
          points,
          ranks: rankBits,
          mahJong: mahJong,
        ),
      });
      continue;
    }
    if (special) continue; // The Dragon and the Dog play alone.
    void add(int reading, int phoenixRank) => out.add(
      _Play(
        mask,
        TurnType.values[reading ~/ _kindUnit],
        count,
        reading % _kindUnit,
        points,
        phoenixRank: phoenixRank,
        ranks: rankBits,
        mahJong: mahJong,
      ),
    );
    final held = rankBits | (mahJong ? 1 << 1 : 0);
    if (!phoenix) {
      final oneSuit = !mahJong && suitBits & (suitBits - 1) == 0;
      final reading = _natural(counts, held, count, oneSuit: oneSuit);
      if (reading >= 0) add(reading, 0);
      continue;
    }
    // The Phoenix for each rank 2..A: what the cards make with a natural
    // card of that rank in no suit (a Phoenix combination is never a bomb).
    // Readings with the same kind and value appear once.
    final start = out.length;
    for (var v = 2; v <= 14; v++) {
      counts[v]++;
      final reading = _natural(counts, held | 1 << v, count, oneSuit: false);
      counts[v]--;
      if (reading < 0) continue;
      final kind = TurnType.values[reading ~/ _kindUnit];
      if (kind == TurnType.bomb) continue;
      var known = false;
      for (var i = start; i < out.length && !known; i++) {
        known = out[i].kind == kind && out[i].value == reading % _kindUnit;
      }
      if (!known) add(reading, v);
    }
  }
  return out;
}

/// A reading of [_natural]: the kind's index times this plus twice the value
/// (at most 428).
const int _kindUnit = 1024;

/// The combination of [n] >= 2 cards, [counts] per rank 1..14 ([held]: the
/// ranks as bits), as [_kindUnit] packs it, or -1. [oneSuit]: all are
/// natural rank cards of one suit.
int _natural(Int32List counts, int held, int n, {required bool oneSuit}) {
  final top = held.bitLength - 1;
  if (held & (held - 1) == 0) {
    return switch (n) {
      2 => TurnType.pair.index * _kindUnit + 2 * top,
      3 => TurnType.triplet.index * _kindUnit + 2 * top,
      4 => TurnType.bomb.index * _kindUnit + 2 * top,
      _ => -1,
    };
  }
  var ranks = 0;
  var low = 0;
  var triple = 0;
  var pairs = true;
  for (var r = top; r >= 1; r--) {
    final c = counts[r];
    if (c == 0) continue;
    ranks++;
    low = r;
    if (c == 3) triple = r;
    if (c != 2) pairs = false;
  }
  if (n == 5 && ranks == 2) {
    return triple > 0 ? TurnType.fullHouse.index * _kindUnit + 2 * triple : -1;
  }
  if (top - low + 1 != ranks) return -1;
  if (n >= 5 && ranks == n) {
    return oneSuit
        ? TurnType.bomb.index * _kindUnit + 2 * (20 * (n - 4) + top)
        : TurnType.straight.index * _kindUnit + 2 * top;
  }
  if (n >= 4 && pairs) return TurnType.pairStraight.index * _kindUnit + 2 * top;
  return -1;
}

// ---------------------------------------------------------------------------
// The game
// ---------------------------------------------------------------------------

/// Who holds the trick: T, C, or (at the root only) F or S.
enum _Who { t, c, f, s }

/// The one-on-one endgame of one decision: the two starting hands, their
/// plays, the seats, and the table of solved lead positions.
final class _Game {
  final EndgameTable owner;
  final GameEngineState state;
  final String tId;
  final String cId;
  final String fId;
  final String sId;
  final List<Card> tHand;
  final List<Card> cHand;
  final List<_Play> tPlays;
  final List<_Play> cPlays;

  /// The natural cards of each rank (index 2..14) in T's / C's hand.
  final List<int> tRanks;
  final List<int> cRanks;

  /// Where the lead goes after a Dog by T / C, and after a trick held by
  /// F / S: true for T.
  final bool dogToT;
  final bool dogToC;
  final bool fReturnsToT;
  final bool sReturnsToT;
  final _Memo memo = _Memo();

  _Game._(
    this.owner,
    this.state,
    this.tId,
    this.cId,
    this.fId,
    this.sId,
    this.tHand,
    this.cHand,
    this.tPlays,
    this.cPlays,
    this.tRanks,
    this.cRanks,
    this.dogToT,
    this.dogToC,
    this.fReturnsToT,
    this.sReturnsToT,
  );

  factory _Game.of(GameEngineState state, EndgameTable owner) {
    final order = state.scoreTracker.state.finishOrder;
    final fId = order[0];
    final sId = order[1];
    final seat = {for (final p in state.players) p.id: p.seat};
    final index = {
      for (var i = 0; i < state.players.length; i++) state.players[i].id: i,
    };
    final active = [
      for (final p in state.players)
        if (state.hands[p.id]!.isNotEmpty) p.id,
    ];
    final tId = active.firstWhere((id) => seat[id]! % 2 == seat[fId]! % 2);
    final cId = active.firstWhere((id) => id != tId);
    // nextActiveIndex: the next seat (in player order) still in the round.
    String nextActive(int from) {
      var i = (from + 1) % state.players.length;
      while (!active.contains(state.players[i].id)) {
        i = (i + 1) % state.players.length;
      }
      return state.players[i].id;
    }

    // The Dog hands the lead to the partner (out), so to the next player
    // after the partner still in the round.
    bool dogTo(String id) => nextActive((index[id]! + 2) % 4) == tId;
    final tHand = List<Card>.of(state.hands[tId]!);
    final cHand = List<Card>.of(state.hands[cId]!);
    return _Game._(
      owner,
      state,
      tId,
      cId,
      fId,
      sId,
      tHand,
      cHand,
      _canonical(_byLength(_plays(tHand)), tHand),
      _canonical(_byLength(_plays(cHand)), cHand),
      [for (var r = 0; r <= 14; r++) _rankMask(tHand, r)],
      [for (var r = 0; r <= 14; r++) _rankMask(cHand, r)],
      dogTo(tId),
      dogTo(cId),
      nextActive(index[fId]!) == tId,
      nextActive(index[sId]!) == tId,
    );
  }

  static List<_Play> _byLength(List<_Play> plays) =>
      plays..sort((a, b) => b.length - a.length);

  /// Sets [_Play.below] for the plays of [hand] when its suits cannot
  /// matter: no straight flush (five natural cards of one suit in a row)
  /// can be made from it. Then cards of one rank are interchangeable for
  /// every rule (combinations, bombs, points, the wish), so a play and the
  /// same play with other cards of its ranks lead to the same position up
  /// to which card is which, and searching one of them (the earliest cards
  /// in the hand) is enough.
  static List<_Play> _canonical(List<_Play> plays, List<Card> hand) {
    for (final suit in CardColor.values) {
      final ranks = {
        for (final c in hand)
          if (c.face.isRank && c.color == suit) c.value.toInt(),
      };
      for (final r in ranks) {
        if (List.generate(5, (k) => r + k).every(ranks.contains)) {
          return plays;
        }
      }
    }
    for (final play in plays) {
      var below = 0;
      for (var i = 0; i < hand.length; i++) {
        if (play.mask & (1 << i) == 0 || !hand[i].face.isRank) continue;
        for (var j = 0; j < i; j++) {
          if (hand[j].face == hand[i].face) below |= 1 << j;
        }
      }
      play.below = below & ~play.mask;
    }
    return plays;
  }

  int get _tFull => (1 << tHand.length) - 1;
  int get _cFull => (1 << cHand.length) - 1;

  /// [wish] when a natural card of its rank is still in [t] or [c], else
  /// none (0): nobody can fulfil it any more.
  int _live(int wish, int t, int c) =>
      wish != 0 && (t & tRanks[wish] | c & cRanks[wish]) != 0 ? wish : 0;

  bool _must(int t, int c, bool moverT, _Top top, int wish) => moverT
      ? _mustWish(tPlays, t, tRanks[wish], top, wish)
      : _mustWish(cPlays, c, cRanks[wish], top, wish);

  /// Every legal action of [playerId] at the root and the search of its W
  /// (fail-soft within the window it is given).
  List<(GameAction, int Function(int alpha, int beta))> rootActions(
    String playerId,
  ) {
    final moverT = playerId == tId;
    final top = _Top.of(state.deck.turn);
    final holderId = state.lastPlayedBy;
    final holder = top.isLead
        ? _Who.t
        : holderId == tId
        ? _Who.t
        : holderId == cId
        ? _Who.c
        : holderId == fId
        ? _Who.f
        : _Who.s;
    var pts = 0;
    for (final c in state.currentTrickCards) {
      pts += _cardPoints(c);
    }
    final bC = state.scoreTracker.state.playerRoundPoints[cId] ?? 0;
    final t = _tFull;
    final c = _cFull;
    final wish = _live(_wishRank(state.deck.wish), t, c);
    final must = _must(t, c, moverT, top, wish);
    final hand = moverT ? tHand : cHand;
    final plays = moverT ? tPlays : cPlays;
    final out = <(GameAction, int Function(int, int))>[];
    for (final play in plays) {
      if (!top.beatenBy(play) || must && !play.fulfils(wish)) continue;
      if (!play.mahJong) {
        out.add((
          play.action(playerId, hand, top),
          (a, b) =>
              _play(t, c, top, holder, moverT, pts, bC, wish, play, null, a, b),
        ));
        continue;
      }
      for (final w in _wishOptions) {
        final set = _wishRank(w);
        out.add((
          play.action(playerId, hand, top, w),
          (a, b) =>
              _play(t, c, top, holder, moverT, pts, bC, wish, play, set, a, b),
        ));
      }
    }
    if (!top.isLead && !must) {
      out.add((
        PassAction(playerId: playerId),
        (a, b) => _pass(t, c, top, holder, moverT, pts, bC, wish, a, b),
      ));
    }
    return out;
  }

  /// The round points of [playerId]'s team minus the opponents' when F's
  /// team gains [w] more points.
  int roundDiff(int w, String playerId) {
    final score = state.scoreTracker.state;
    final teamF =
        (score.playerRoundPoints[fId] ?? 0) +
        (score.playerRoundPoints[tId] ?? 0) +
        w;
    var diff = 2 * teamF - 100;
    // Tichu bonuses: every call is decided (only F can have won).
    for (final MapEntry(:key, :value) in score.tichuCalls.entries) {
      if (value == TichuCall.none) continue;
      final points = value == TichuCall.grandTichu ? 200 : 100;
      final delta = key == fId ? points : -points;
      diff += _sameTeam(key, fId) ? delta : -delta;
    }
    return _sameTeam(playerId, fId) ? diff : -diff;
  }

  bool _sameTeam(String a, String b) {
    int seatOf(String id) => state.players.firstWhere((p) => p.id == id).seat;
    return seatOf(a) % 2 == seatOf(b) % 2;
  }

  /// W of the lead position: [t] and [c] the hands (masks over the
  /// starting hands), T leads when [leaderT], C holds [bC] points, [wish]
  /// (live, see [_live]) is wished.
  ///
  /// Fail-soft within ([alpha], [beta]) like [_trick]. The table keeps for
  /// each position the bounds its searches proved (exact once they meet)
  /// and narrows the window with them.
  int _lead(
    int t,
    int c,
    bool leaderT,
    int bC,
    int wish, [
    int alpha = _minusInfinity,
    int beta = _plusInfinity,
  ]) {
    final key =
        ((((t * (_cFull + 1) + c) * 2) + (leaderT ? 1 : 0)) * 64 +
                (bC + 25) ~/ 5) *
            16 +
        wish;
    var lower = _minusInfinity;
    var upper = _plusInfinity;
    final i = memo.find(key);
    if (i >= 0) {
      lower = memo.lower(i);
      upper = memo.upper(i);
      if (lower == upper || lower >= beta) return lower;
      if (upper <= alpha) return upper;
    }
    final a = max(alpha, lower);
    final b = min(beta, upper);
    final v = _trick(t, c, _Top.lead, _Who.t, leaderT, 0, bC, wish, a, b);
    if (v <= a) {
      upper = v;
    } else if (v >= b) {
      lower = v;
    } else {
      lower = upper = v;
    }
    memo.put(key, lower, upper);
    return v;
  }

  /// W with [moverT] (T, else C) to answer [top], held by [holder], with
  /// [pts] points in the trick and [wish] (live) wished.
  int _trick(
    int t,
    int c,
    _Top top,
    _Who holder,
    bool moverT,
    int pts,
    int bC,
    int wish, [
    int alpha = _minusInfinity,
    int beta = _plusInfinity,
  ]) {
    if (++owner.nodes > owner.nodeBudget) throw _BudgetExceeded();
    final hand = moverT ? t : c;
    final plays = moverT ? tPlays : cPlays;
    final must = _must(t, c, moverT, top, wish);
    var a = alpha;
    var b = beta;
    var best = moverT ? _minusInfinity : _plusInfinity;
    // Fail-soft alpha-beta: the exact value when it lies in (alpha, beta),
    // else a bound on the side the window was left on. Plays come longest
    // first (going out among the first); the pass last.
    for (final play in plays) {
      if (play.mask & hand != play.mask || hand & play.below != 0) continue;
      if (!top.beatenBy(play)) continue;
      if (must && !play.fulfils(wish)) continue;
      final v = _play(
        t,
        c,
        top,
        holder,
        moverT,
        pts,
        bC,
        wish,
        play,
        null,
        a,
        b,
      );
      if (moverT) {
        if (v > best) best = v;
        if (best > a) a = best;
      } else {
        if (v < best) best = v;
        if (best < b) b = best;
      }
      if (a >= b) return best;
    }
    if (!top.isLead && !must) {
      final v = _pass(t, c, top, holder, moverT, pts, bC, wish, a, b);
      if (moverT ? v > best : v < best) best = v;
    }
    return best;
  }

  int _pass(
    int t,
    int c,
    _Top top,
    _Who holder,
    bool moverT,
    int pts,
    int bC,
    int wish, [
    int alpha = _minusInfinity,
    int beta = _plusInfinity,
  ]) {
    final nextT = !moverT;
    final returnT = switch (holder) {
      _Who.t => true,
      _Who.c => false,
      _Who.f => fReturnsToT,
      _Who.s => sReturnsToT,
    };
    if (nextT != returnT) {
      // A finished player holds the trick and the lead returns to the
      // player after the next one: the next one answers.
      return _trick(t, c, top, holder, nextT, pts, bC, wish, alpha, beta);
    }
    var w = 0;
    var b = bC;
    switch (holder) {
      case _Who.t:
        // T gives a Dragon trick to C.
        top.isDragon ? b += pts : w += pts;
      case _Who.c:
        // C gives a Dragon trick to T or F: F's team's either way.
        top.isDragon ? w += pts : b += pts;
      case _Who.f:
        w += pts;
      case _Who.s:
        break;
    }
    return w + _lead(t, c, returnT, b, wish, alpha - w, beta - w);
  }

  /// W after [play] with [wish] wished before it; a Mah Jong play sets
  /// [setWish] (0: none), or, when null, the best wish of the mover.
  int _play(
    int t,
    int c,
    _Top top,
    _Who holder,
    bool moverT,
    int pts,
    int bC,
    int wish,
    _Play play, [
    int? setWish,
    int alpha = _minusInfinity,
    int beta = _plusInfinity,
  ]) {
    final nt = moverT ? t & ~play.mask : t;
    final nc = moverT ? c : c & ~play.mask;
    final out = (moverT ? nt : nc) == 0;
    if (play.mahJong && !out) {
      if (setWish != null) {
        final w = _live(setWish, nt, nc);
        return _after(nt, nc, top, moverT, pts, bC, w, play, alpha, beta);
      }
      // The mover's wish: none or a rank the opponent holds. A rank nobody
      // holds is none; one only the mover holds binds only the mover (the
      // opponent's moves are the same with or without it), so it is worth
      // at most none.
      var a = alpha;
      var b = beta;
      var best = moverT ? _minusInfinity : _plusInfinity;
      for (var w = 0; w <= 14; w++) {
        if (w == 1 ||
            w != 0 && (moverT ? nc & cRanks[w] : nt & tRanks[w]) == 0) {
          continue;
        }
        final v = _after(nt, nc, top, moverT, pts, bC, w, play, a, b);
        if (moverT) {
          if (v > best) best = v;
          if (best > a) a = best;
        } else {
          if (v < best) best = v;
          if (best < b) b = best;
        }
        if (a >= b) break;
      }
      return best;
    }
    final w = play.fulfils(wish) ? 0 : _live(wish, nt, nc);
    return _after(nt, nc, top, moverT, pts, bC, w, play, alpha, beta);
  }

  /// W once [play] left [nt] and [nc] with [wish] (live) wished.
  int _after(
    int nt,
    int nc,
    _Top top,
    bool moverT,
    int pts,
    int bC,
    int wish,
    _Play play,
    int alpha,
    int beta,
  ) {
    final out = (moverT ? nt : nc) == 0;
    if (play.kind == TurnType.dog) {
      // Only on a lead: no trick, the lead goes on.
      if (out) return moverT ? bC + _points(nc, cHand) : 0;
      return _lead(nt, nc, moverT ? dogToT : dogToC, bC, wish, alpha, beta);
    }
    final p = pts + play.points;
    final next = play.phoenixSingle
        ? _Top(play.kind, play.length, top.valueOf(play))
        : play.asTop;
    if (out) {
      // T out first: T's trick, C's tricks and hand are F's team's. C out
      // first: nothing more, but a Dragon trick C must give away.
      if (moverT) return p + bC + _points(nc, cHand);
      return next.isDragon ? p : 0;
    }
    return _trick(
      nt,
      nc,
      next,
      moverT ? _Who.t : _Who.c,
      !moverT,
      p,
      bC,
      wish,
      alpha,
      beta,
    );
  }

  static int _points(int mask, List<Card> hand) {
    var total = 0;
    for (var i = 0; i < hand.length; i++) {
      if (mask & (1 << i) != 0) total += _cardPoints(hand[i]);
    }
    return total;
  }
}

/// The buffers of a [_Memo] of one capacity.
typedef _Table = ({
  Int32List low,
  Int32List high,
  Int16List lower,
  Int16List upper,
});

/// Open-addressing table of lead positions: keys (integers below 2^53, kept
/// as their low 26 and high 27 bits: exact on the web, and natively without
/// `int.toDouble`, which allocates its result) and the bounds proved on
/// their values, 12 bytes a position.
final class _Memo {
  /// The tables by capacity (`1 << (12 + level)`), kept between decisions:
  /// a solver runs to its end before the next one starts, so one set per
  /// isolate does, and a decision only clears the smallest. Larger levels
  /// than [_kept] (tens of MB) are not kept.
  static final List<_Table> _tables = [];
  static const int _kept = 8;

  static const int _half = 67108864; // 2^26

  late Int32List _low;

  /// -1: an empty slot.
  late Int32List _high;
  late Int16List _lower;
  late Int16List _upper;
  int _level = 0;
  int size = 0;

  _Memo() {
    _use(0);
  }

  /// Switches to an empty table of [level].
  void _use(int level) {
    _level = level;
    final _Table table;
    if (level < _tables.length) {
      table = _tables[level];
    } else {
      final n = 1 << (12 + level);
      table = (
        low: Int32List(n),
        high: Int32List(n),
        lower: Int16List(n),
        upper: Int16List(n),
      );
      if (level < _kept) _tables.add(table);
    }
    _low = table.low;
    _high = table.high..fillRange(0, table.high.length, -1);
    _lower = table.lower;
    _upper = table.upper;
  }

  /// Unbounded, as stored (the values themselves stay far inside).
  static const int _none = 32767;

  /// The slot of the key in halves [low] and [high], or the empty one it
  /// goes to.
  int _slot(int low, int high) {
    final lows = _low;
    final highs = _high;
    final mask = highs.length - 1;
    var i = _hash(low, high) & mask;
    while (highs[i] != -1 && (highs[i] != high || lows[i] != low)) {
      i = (i + 1) & mask;
    }
    return i;
  }

  /// A 32-bit mix of a key's halves: every product stays below 2^53 and
  /// every bit operation within 32 bits, so the web build computes it
  /// exactly too.
  static int _hash(int low, int high) {
    var h = (low * 0x9E3779 + high * 0x85EBCA) % 4294967296;
    h ^= h ~/ 32768;
    h = ((h % 2097152) * 0x2C1B3 + (h ~/ 2097152) * 0x165667) % 4294967296;
    return h ^ (h ~/ 8192);
  }

  /// The slot of [key], or -1 when it has none.
  int find(int key) {
    final i = _slot(key % _half, key ~/ _half);
    return _high[i] == -1 ? -1 : i;
  }

  int lower(int slot) {
    final v = _lower[slot];
    return v == -_none ? _minusInfinity : v;
  }

  int upper(int slot) {
    final v = _upper[slot];
    return v == _none ? _plusInfinity : v;
  }

  void put(int key, int lower, int upper) {
    if (2 * (size + 1) > _high.length) _grow();
    final low = key % _half;
    final high = key ~/ _half;
    final i = _slot(low, high);
    if (_high[i] == -1) size++;
    _low[i] = low;
    _high[i] = high;
    _lower[i] = lower == _minusInfinity ? -_none : lower;
    _upper[i] = upper == _plusInfinity ? _none : upper;
  }

  void _grow() {
    final low = _low;
    final high = _high;
    final lower = _lower;
    final upper = _upper;
    _use(_level + 1);
    for (var i = 0; i < high.length; i++) {
      if (high[i] == -1) continue;
      final j = _slot(low[i], high[i]);
      _low[j] = low[i];
      _high[j] = high[i];
      _lower[j] = lower[i];
      _upper[j] = upper[i];
    }
  }
}
