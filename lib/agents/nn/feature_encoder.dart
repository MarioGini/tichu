import 'dart:typed_data';

import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/claim_analysis.dart';
import 'package:tichu/agents/hand_shape.dart';
import 'package:tichu/agents/partner_convention.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/round_log.dart';
import 'package:tichu/game/scoring/score_data.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/wish_logic.dart';

export 'package:tichu/agents/card_knowledge.dart' show cardSlot, faceRank;
export 'package:tichu/agents/hand_shape.dart';

part 'feature_encoder_state.dart';

/// Fixed-size numeric feature vector for neural network input.
///
/// **Authoritative layout lives in `rl/schema/feature_spec.json` (v10).**
/// `test/agents/feature_layout_test.dart` asserts the constants below match
/// the spec; edit the spec first, then this file.
///
/// State prefix (shared by every legal action of one decision):
///
/// | group          | size | content                                        |
/// |----------------|------|------------------------------------------------|
/// | hand           |  56  | my cards (bitmap)                              |
/// | played         |  56  | cards already out of play this round (bitmap)  |
/// | unseen         |  17  | per-rank count held by the other three players |
/// | trick          |  20  | current trick, winner seat, wish               |
/// | seats          |  27  | left / partner / right: counts, calls, finish  |
/// | self           |  15  | own calls, round + match score context         |
/// | hand_structure |  10  | combinatorial shape of my hand                 |
/// | history        |  66  | per other player: cards played, passes         |
/// | turn           |   1  | out of turn (always 0: bots never interrupt)   |
/// | claim          |   3  | safe-finish analysis of my hand (v7)           |
/// | received       |  51  | schupf card received per sender, by rank (v7)  |
/// | passed         |  51  | my pass to each player while still held (v8)   |
/// | partner_signal |   3  | high cards promised by the partner's card (v10)|
///
/// Action suffix (one per legal action): type, strength, which cards it
/// uses, whether it can be beaten by unseen cards, and the shape of the hand
/// that remains after playing it, then the claim analysis of that hand
/// (v7) and the graded beatability features (v9).
///
/// Everything here is public information from the acting player's point of
/// view. "Played" and "unseen" are derived as the complement of all hands in
/// the snapshot, which equals the publicly visible set of played cards. This
/// requires a full-information [GameSnapshot] (local engine / headless) in the
/// play phase; in other phases both groups are zero.

const int handFeatureCount = 56;
const int playedFeatureCount = 56;
const int unseenFeatureCount = 17;
const int trickFeatureCount = 20;
const int seatsFeatureCount = 27;
const int selfFeatureCount = 15;
const int handStructureFeatureCount = 10;
const int historyFeatureCount = 66;
const int turnFeatureCount = 1;
const int claimFeatureCount = 3;
const int receivedRankFeatureCount = 51;
const int passedRankFeatureCount = 51;
const int partnerSignalFeatureCount = 3;
const int actionFeatureCount = 58;

const int handOffset = 0;
const int playedOffset = handOffset + handFeatureCount; // 56
const int unseenOffset = playedOffset + playedFeatureCount; // 112
const int trickOffset = unseenOffset + unseenFeatureCount; // 129
const int seatsOffset = trickOffset + trickFeatureCount; // 149
const int selfOffset = seatsOffset + seatsFeatureCount; // 176
const int handStructureOffset = selfOffset + selfFeatureCount; // 191
const int historyOffset =
    handStructureOffset + handStructureFeatureCount; // 201
const int turnOffset = historyOffset + historyFeatureCount; // 267
const int claimOffset = turnOffset + turnFeatureCount; // 268
const int receivedOffset = claimOffset + claimFeatureCount; // 271
const int passedOffset = receivedOffset + receivedRankFeatureCount; // 322
const int partnerSignalOffset = passedOffset + passedRankFeatureCount; // 373
const int actionOffset = partnerSignalOffset + partnerSignalFeatureCount; // 376

/// Offset of the after-action claim features within the action part.
const int actionClaimOffset = 51;

/// Offset of the graded beatability features (v9) within the action part.
const int actionBeatOffset = actionClaimOffset + 3; // 54

/// Length of the per-decision state prefix (all groups before `action`).
const int stateFeatureCount = actionOffset;
const int totalFeatureCount = stateFeatureCount + actionFeatureCount; // 434

/// Encode the state prefix for [playerId].
Float64List encodeStateFeatures({
  required GameSnapshot snapshot,
  required String playerId,
}) => FeatureEncoder(snapshot: snapshot, playerId: playerId).stateFeatures;

/// Per-decision feature encoder. Analyses the snapshot once; state features
/// are computed lazily and cached, action features are computed per call.
class FeatureEncoder {
  final GameSnapshot snapshot;
  final String playerId;

  final int _mySeat;
  final List<Card> _hand;

  /// The cards in my hand.
  final CardMasks _handCards;

  /// Shared, cached card knowledge (played / unseen cards).
  final CardKnowledge _k;

  late final HandShape _handShape = HandShape.fromMasks(_handCards);

  late final ClaimSolver _claimSolver = ClaimSolver.of(_k);

  /// Claim analysis of my current hand (its score is also the after-pass
  /// value), see [ClaimResult.writeScore].
  late final ClaimHand _claimHand = _claimSolver.handOf(_handCards);
  int get _handClaim => _claimHand.score;

  /// Where [stateFeatures] are written (null: a new list): a caller that
  /// reads them before its next decision reuses one buffer.
  final Float64List? _stateBuffer;

  FeatureEncoder({
    required this.snapshot,
    required this.playerId,
    this._stateBuffer,
  }) : _mySeat = _seatOf(snapshot, playerId),
       _hand = snapshot.hands[playerId] ?? const <Card>[],
       _handCards = _masksOf(snapshot.hands[playerId] ?? const <Card>[]),
       _k = CardKnowledge.of(snapshot, playerId);

  // ── State ────────────────────────────────────────────────────────────────

  late final Float64List stateFeatures = _encodeState(_emptyState());

  /// The groups of [stateFeatures] the value transformer reads (hand, trick,
  /// seats, self), the others zero: a search ends every rollout with them.
  Float64List valueStateFeatures() => _encodeValueState(_emptyState());

  /// Copied over a buffer to clear it: natively `fillRange` of a typed list
  /// writes each number through a call.
  static final Float64List _zeros = Float64List(stateFeatureCount);

  Float64List _emptyState() {
    final buffer = _stateBuffer;
    return buffer == null
        ? Float64List(stateFeatureCount)
        : (buffer..setRange(0, stateFeatureCount, _zeros));
  }

  // ── Action ───────────────────────────────────────────────────────────────

  /// Encode one action. [play] is ignored when [isPass] is true.
  Float64List actionFeatures(TichuTurn play, {bool isPass = false}) {
    final f = Float64List(actionFeatureCount);
    writeActionFeatures(play, f, 0, isPass: isPass);
    return f;
  }

  /// Write the action features of [play] into [out] starting at [offset].
  /// Lets hot paths reuse one buffer (state prefix + action suffix).
  void writeActionFeatures(
    TichuTurn play,
    Float64List out,
    int offset, {
    bool isPass = false,
  }) {
    for (var i = 0; i < actionFeatureCount; i++) {
      out[offset + i] = 0.0;
    }
    final pass = isPass || play.type == TurnType.none || play.cards.isEmpty;
    if (pass) {
      out[offset + 0] = 1.0;
      out[offset + 40] = _hand.length / 14.0;
      _handShape.writeTo(out, offset + 41);
      ClaimResult.writeScore(_handClaim, out, offset + actionClaimOffset);
      return;
    }

    final deck = snapshot.deck;
    final lead = _isLead(deck);
    final isDog =
        play.cards.length == 1 && play.cards.first.face == CardFace.dog;
    switch (play.type) {
      case TurnType.single:
        out[offset + (isDog ? 8 : 1)] = 1.0;
      case TurnType.pair:
        out[offset + 2] = 1.0;
      case TurnType.triplet:
        out[offset + 3] = 1.0;
      case TurnType.fullHouse:
        out[offset + 4] = 1.0;
      case TurnType.straight:
        out[offset + 5] = 1.0;
      case TurnType.pairStraight:
        out[offset + 6] = 1.0;
      case TurnType.bomb:
        out[offset + 7] = 1.0;
      case TurnType.dog:
        out[offset + 8] = 1.0;
      case TurnType.none || TurnType.empty:
        break;
    }

    out[offset + 9] = _signedUnit(play.value / 25.0);
    out[offset + 10] = play.cards.length / 14.0;
    if (!lead) {
      out[offset + 11] = _signedUnit((play.value - deck.turn.value) / 25.0);
    }

    var maxRank = 0.0;
    var minRank = double.infinity;
    final remaining = _remaining..copy(_handCards);
    var left = _hand.length;
    final cards = play.cards;
    for (var i = 0; i < cards.length; i++) {
      final card = cards[i];
      final slot = cardSlot(card);
      if (slot >= 0 && remaining.has(slot)) {
        remaining.toggle(slot);
        left--;
      }
      final hist = _histIndex(card);
      if (hist >= 0) {
        out[offset + 23 + hist] += hist < 13 ? 0.25 : 1.0;
      }
      final r = _effectiveRank(card);
      if (r > maxRank) maxRank = r;
      if (r < minRank) minRank = r;
      switch (card.face) {
        case CardFace.phoenix:
          out[offset + 12] = 1.0;
        case CardFace.dragon:
          out[offset + 13] = 1.0;
        case CardFace.mahJong:
          out[offset + 14] = 1.0;
        case _:
          break;
      }
    }
    out[offset + 15] = maxRank / 15.0;
    out[offset + 16] = (minRank.isFinite ? minRank : 0.0) / 15.0;
    out[offset + 17] = _signedUnit(pointsForCards(play.cards) / 25.0);

    if (!lead && deck.currentWinner.isNotEmpty) {
      out[offset + 18] = _relativeSeat(deck.currentWinner) == 2 ? 1.0 : 0.0;
    }
    final wish = snapshot.activeWish;
    if (wish != CardFace.none) {
      for (var i = 0; i < cards.length; i++) {
        if (cards[i].face == wish) {
          out[offset + 19] = 1.0;
          break;
        }
      }
    }

    out[offset + 20] = left == 0 ? 1.0 : 0.0;

    // Bombs are ignored on purpose: the bomb threat always exists and is
    // rare, so "unbeatable" means no non-bomb play can beat it.
    out[offset + 21] = _k.isUnbeatable(play) ? 1.0 : 0.0;

    final after = _after..load(remaining);
    if (play.type != TurnType.bomb && after.bombs < _handShape.bombs) {
      out[offset + 22] = 1.0;
    }
    out[offset + 40] = left / 14.0;
    after.writeTo(out, offset + 41);
    ClaimResult.writeScore(
      _claimSolver.after(_claimHand, play.cards, remaining),
      out,
      offset + actionClaimOffset,
    );

    // Graded beatability (v9): how many plays of the unseen cards beat
    // this one; for a single the share of unseen cards that beat it (the
    // chance a one-card opponent's last card does); whether the left /
    // right opponent still holds enough cards to answer it.
    final beaters = _k.beaterCount(play);
    if (beaters > 0) {
      final o = offset + actionBeatOffset;
      out[o] = _unit(beaters / (play.type == TurnType.single ? 16.0 : 13.0));
      if (play.type == TurnType.single) {
        final total = _k.unseenTotal;
        if (total > 0) out[o + 1] = _unit(beaters / total);
      }
      if (_leftCount >= play.cards.length) out[o + 2] = 1.0;
      if (_rightCount >= play.cards.length) out[o + 3] = 1.0;
    }
  }

  // ── Helpers ──────────────────────────────────────────────────────────────

  /// Cards held by the opponent to the left / right (0 if no such seat).
  late final int _leftCount = _handCountAtSeat((_mySeat + 1) % 4);
  late final int _rightCount = _handCountAtSeat((_mySeat + 3) % 4);

  int _handCountAtSeat(int seat) {
    final p = _playerAtSeat(seat);
    return p == null ? 0 : (snapshot.hands[p.id]?.length ?? 0);
  }

  /// The seat of [otherId] seen from mine (0 me, 1 left, 2 partner, 3
  /// right), -1 for nobody's id.
  int _relativeSeat(String otherId) {
    final players = snapshot.players;
    // Nearly always the very string of the player list: no comparison of
    // characters then.
    for (var i = 0; i < players.length; i++) {
      final p = players[i];
      if (identical(p.id, otherId)) return (p.seat - _mySeat + 4) % 4;
    }
    for (var i = 0; i < players.length; i++) {
      final p = players[i];
      if (p.id == otherId) return (p.seat - _mySeat + 4) % 4;
    }
    return -1;
  }

  GamePlayer? _playerAtSeat(int seat) {
    final players = snapshot.players;
    for (var i = 0; i < players.length; i++) {
      if (players[i].seat == seat) return players[i];
    }
    return null;
  }
}

/// [x] clamped to 0..1 / -1..1 (as `clamp`, which boxes its result).
double _unit(double x) => x < 0.0 ? 0.0 : (x > 1.0 ? 1.0 : x);
double _signedUnit(double x) => x < -1.0 ? -1.0 : (x > 1.0 ? 1.0 : x);

bool _isLead(DeckState deck) =>
    deck.turn.type == TurnType.empty ||
    deck.turn.type == TurnType.none ||
    deck.turn.type == TurnType.dog;

int _seatOf(GameSnapshot snapshot, String playerId) {
  final players = snapshot.players;
  for (var i = 0; i < players.length; i++) {
    if (players[i].id == playerId) return players[i].seat;
  }
  return 0;
}

CardMasks _masksOf(List<Card> cards) {
  final masks = CardMasks();
  for (var i = 0; i < cards.length; i++) {
    final slot = cardSlot(cards[i]);
    if (slot >= 0) masks.toggle(slot);
  }
  return masks;
}

/// The hand after a play (scratch of [FeatureEncoder.writeActionFeatures]).
final CardMasks _remaining = CardMasks();
final HandShape _after = HandShape();

/// Rank used for highest/lowest-rank features. A played phoenix takes its
/// assigned value; dragon = 15, mahjong = 1, dog = 0.
double _effectiveRank(Card card) => switch (card.face) {
  CardFace.dragon => 15,
  CardFace.dog || CardFace.none => 0,
  CardFace.phoenix =>
    card.value < 0.0
        ? 0.0
        : card.value > 15.0
        ? 15.0
        : card.value,
  _ => faceRank(card.face).toDouble(),
};

/// Index into the 17-wide rank histogram (r2..rA, mahjong, dog, phoenix,
/// dragon) or -1.
int _histIndex(Card card) => _histByFace[card.face.index];

/// [_histIndex] by [CardFace] index: none, Mah Jong, two .. ace, Dragon,
/// Phoenix, Dog.
const List<int> _histByFace = [
  -1, 13, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 16, 15, 14, //
];
