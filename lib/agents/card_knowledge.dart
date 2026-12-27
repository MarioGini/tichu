import 'dart:typed_data';

import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// Exact, public card knowledge for one player at one point of a round.
///
/// Every card is either in my hand, already played (visible to everyone),
/// or *unseen* (somewhere in the other three hands). In the play phase the
/// played set equals the complement of all hands in the snapshot, so this is
/// deterministic and leaks nothing about who holds which unseen card.
/// Requires a full-information [GameSnapshot] (local engine / headless); in
/// other phases nothing is tracked and every query answers conservatively.
///
/// Shared by the hand-written strategies and the NN feature encoder. Use
/// [CardKnowledge.of], which keeps the last instance.
class CardKnowledge {
  final String playerId;

  /// False outside the play phase: then [isSlotPlayed] is always false and
  /// [canBeBeaten] always true.
  final bool isTracking;

  /// Per slot (see [cardSlot]): 1 = my hand, 2 = unseen, 0 = played.
  final Uint8List _owner;

  /// Unseen copies per rank, index = [faceRank] (1 = mahjong, 2..14).
  final Uint8List _unseenRank;

  /// Unseen cards per colour, bit = rank (2..14).
  final Int32List _unseenSuit;

  static const int slotCount = 56;
  static const int mahJongSlot = 52;
  static const int dogSlot = 53;
  static const int phoenixSlot = 54;
  static const int dragonSlot = 55;

  /// The last instance built and its snapshot ([CardKnowledge.of]).
  static GameSnapshot? _lastSnapshot;
  static CardKnowledge? _last;

  /// The knowledge of [playerId] in [snapshot]. The last one is kept: a
  /// decision asks several times in a row (features, wish, call).
  /// Snapshots do not change while they are read, so the analysis holds.
  factory CardKnowledge.of(GameSnapshot snapshot, String playerId) {
    final last = _last;
    if (last != null &&
        identical(_lastSnapshot, snapshot) &&
        last.playerId == playerId) {
      return last;
    }
    _lastSnapshot = snapshot;
    return _last = CardKnowledge.fromSnapshot(snapshot, playerId);
  }

  CardKnowledge.fromSnapshot(GameSnapshot snapshot, this.playerId)
    : isTracking = snapshot.phase == GamePhase.play,
      _owner = Uint8List(slotCount),
      _unseenRank = Uint8List(15),
      _unseenSuit = Int32List(4) {
    final own = snapshot.hands[playerId] ?? const <Card>[];
    for (var i = 0; i < own.length; i++) {
      final slot = cardSlot(own[i]);
      if (slot >= 0) _owner[slot] = 1;
    }
    if (!isTracking) return;
    final players = snapshot.players;
    for (var p = 0; p < players.length; p++) {
      final id = players[p].id;
      if (id == playerId) continue;
      final cards = snapshot.hands[id] ?? const <Card>[];
      for (var i = 0; i < cards.length; i++) {
        final slot = cardSlot(cards[i]);
        if (slot < 0 || _owner[slot] != 0) continue;
        _owner[slot] = 2;
        final card = cards[i];
        if (slot <= mahJongSlot) _unseenRank[card.face.index]++;
        if (slot < mahJongSlot) {
          _unseenSuit[card.color.index] |= 1 << card.face.index;
        }
      }
    }
  }

  // ── Basic queries ────────────────────────────────────────────────────────

  /// Held by one of the other three players (false when not tracking).
  bool isUnseen(Card card) => isTracking && _slotIs(card, 2);

  bool isSlotPlayed(int slot) => isTracking && _owner[slot] == 0;

  /// Unseen copies of [face] (0..4; 0..1 for specials).
  int unseenCount(CardFace face) {
    if (!isTracking) return 0;
    return switch (face) {
      CardFace.dog => _owner[dogSlot] == 2 ? 1 : 0,
      CardFace.phoenix => _owner[phoenixSlot] == 2 ? 1 : 0,
      CardFace.dragon => _owner[dragonSlot] == 2 ? 1 : 0,
      CardFace.none => 0,
      _ => _unseenRank[faceRank(face)],
    };
  }

  /// Unseen copies per rank, index = [faceRank] (1 = Mah Jong, 2..14);
  /// all zero when not tracking. A view of the internal counts: do not
  /// modify.
  Uint8List get unseenRankCounts => _unseenRank;

  bool get phoenixUnseen => unseenCount(CardFace.phoenix) == 1;
  bool get dragonUnseen => unseenCount(CardFace.dragon) == 1;
  bool get dogUnseen => unseenCount(CardFace.dog) == 1;

  // ── Beatability ──────────────────────────────────────────────────────────

  /// Whether the unseen cards can form a non-bomb play that beats [play].
  ///
  /// Bombs are deliberately ignored: the bomb threat always exists and is
  /// rare. Examples: a single ace cannot be beaten once dragon and phoenix
  /// are out; a pair of kings once no two aces (or ace + phoenix) remain.
  /// Conservative (`true`) when not tracking.
  bool canBeBeaten(TichuTurn play) {
    if (!isTracking) return true;
    switch (play.type) {
      case TurnType.none || TurnType.empty:
        return true;
      case TurnType.fullHouse:
        // Higher triplet plus any pair of another rank; the phoenix can
        // complete at most one of the two.
        final u = _unseenRank;
        final phx = phoenixUnseen;
        for (var t = 2; t <= 14; t++) {
          if (t <= play.value) continue;
          final tripletNeedsPhoenix = u[t] < 3;
          if (tripletNeedsPhoenix && !(phx && u[t] == 2)) continue;
          for (var p = 2; p <= 14; p++) {
            if (p == t) continue;
            if (u[p] >= 2 || (!tripletNeedsPhoenix && phx && u[p] == 1)) {
              return true;
            }
          }
        }
        return false;
      case _:
        return play.cards.isEmpty || beaterCount(play) > 0;
    }
  }

  /// How many distinct non-bomb plays of the unseen cards beat [play]: for
  /// a single the unseen higher cards (Phoenix and Dragon included), for
  /// other types the higher ranks (pairs, triplets, full houses by triplet
  /// rank) or tops (straights, pair straights) the unseen cards can form.
  /// A graded [canBeBeaten] (0 = unbeatable), except that a full house
  /// counts higher triplets without checking for a pair to go with them.
  int beaterCount(TichuTurn play) {
    if (!isTracking || play.cards.isEmpty) return 0;
    final u = _unseenRank;
    final phx = phoenixUnseen;
    final v = play.value;
    final n = play.cards.length;
    var count = 0;
    switch (play.type) {
      case TurnType.single:
        final face = play.cards.first.face;
        if (face == CardFace.dragon || face == CardFace.dog) return 0;
        for (var r = 2; r <= 14; r++) {
          if (r > v) count += u[r];
        }
        if (phx) count++;
        if (dragonUnseen) count++;
      case TurnType.pair || TurnType.triplet:
        final k = play.type == TurnType.pair ? 2 : 3;
        for (var r = 2; r <= 14; r++) {
          if (r > v && (u[r] >= k || (phx && u[r] == k - 1))) count++;
        }
      case TurnType.fullHouse:
        for (var t = 2; t <= 14; t++) {
          if (t > v && (u[t] >= 3 || (phx && u[t] == 2))) count++;
        }
      case TurnType.straight:
        for (var top = v.floor() + 1; top <= 14; top++) {
          final low = top - n + 1;
          if (low < 1) continue;
          var missing = 0;
          var missingIsMahJong = false;
          for (var r = low; r <= top; r++) {
            if (u[r] < 1) {
              missing++;
              if (r == 1) missingIsMahJong = true;
            }
          }
          if (missing == 0 || (missing == 1 && phx && !missingIsMahJong)) {
            count++;
          }
        }
      case TurnType.pairStraight:
        final pairs = n ~/ 2;
        for (var top = v.floor() + 1; top <= 14; top++) {
          final low = top - pairs + 1;
          if (low < 2) continue;
          var missing = 0;
          for (var r = low; r <= top; r++) {
            missing += u[r] >= 2 ? 0 : 2 - u[r];
          }
          if (missing == 0 || (missing == 1 && phx)) count++;
        }
      case TurnType.bomb || TurnType.dog || TurnType.none || TurnType.empty:
        return 0;
    }
    return count;
  }

  /// Unseen cards in total (the other players' hands).
  int get unseenTotal {
    var n = 0;
    for (var r = 1; r <= 14; r++) {
      n += _unseenRank[r];
    }
    if (phoenixUnseen) n++;
    if (dragonUnseen) n++;
    if (dogUnseen) n++;
    return n;
  }

  /// `!canBeBeaten(play)`: wins the trick unless someone bombs.
  bool isUnbeatable(TichuTurn play) => !canBeBeaten(play);

  /// Highest [TichuTurn.bombValue] of a bomb the unseen cards can form, 0
  /// if none. The phoenix cannot be part of a bomb.
  late final double maxUnseenBombValue = _computeMaxUnseenBomb();

  bool get unseenBombPossible => maxUnseenBombValue > 0;

  double _computeMaxUnseenBomb() {
    if (!isTracking) return 0;
    var best = 0.0;
    for (var r = 2; r <= 14; r++) {
      if (_unseenRank[r] == 4) best = TichuTurn.bombValue(4, r.toDouble());
    }
    for (var color = 0; color < 4; color++) {
      final m = _unseenSuit[color];
      if (m & (m >> 1) & (m >> 2) & (m >> 3) & (m >> 4) == 0) continue;
      var run = 0;
      for (var r = 2; r <= 14; r++) {
        run = m & (1 << r) != 0 ? run + 1 : 0;
        if (run < 5) continue;
        final value = TichuTurn.bombValue(run, r.toDouble());
        if (value > best) best = value;
      }
    }
    return best;
  }

  bool _slotIs(Card card, int owner) {
    final slot = cardSlot(card);
    return slot >= 0 && _owner[slot] == owner;
  }
}

/// Card slot in a 56-wide bitmap: `color*13 + (rank-2)` for normal cards
/// (black, green, red, blue; ranks 2..A), then 52 mahjong, 53 dog,
/// 54 phoenix, 55 dragon. -1 for an invalid card.
int cardSlot(Card card) {
  final face = card.face.index;
  if (face > _two - 1 && face <= _ace) {
    if (card.color == CardColor.special) return -1;
    return card.color.index * 13 + face - _two;
  }
  return _specialSlots[face];
}

/// Indices of [CardFace.two] and [CardFace.ace]: a rank's index is its value.
const int _two = 2;
const int _ace = 14;

/// [cardSlot] of the faces without a colour, by index (-1: none).
const List<int> _specialSlots = [
  -1, // none
  CardKnowledge.mahJongSlot,
  -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, // the ranks
  CardKnowledge.dragonSlot,
  CardKnowledge.phoenixSlot,
  CardKnowledge.dogSlot,
];

/// Natural rank: 2..14 for normal cards, 1 for mahjong, 0 otherwise.
int faceRank(CardFace face) => face.index <= _ace ? face.index : 0;
