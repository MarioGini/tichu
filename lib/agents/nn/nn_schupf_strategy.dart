import 'dart:typed_data';

import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/partner_convention.dart';
import 'package:tichu/agents/schupf_strategy.dart';
import 'package:tichu/agents/table_relationships.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// Schupf (card passing) feature layout, mirrored by `rl/schupf_train.py`:
///
/// | block   | size | content                                             |
/// |---------|------|-----------------------------------------------------|
/// | hand    | 56   | my 14 cards before passing (card-slot bitmap)       |
/// | left    | 56   | one-hot card passed to the left opponent            |
/// | partner | 56   | one-hot card passed to the partner                  |
/// | right   | 56   | one-hot card passed to the right opponent           |
/// | context | 8    | per seat (me, partner, left, right): Grand Tichu    |
/// |         |      | called, Tichu called (e.g. announced pre-schupf)    |
abstract final class SchupfFeatures {
  static const int handOffset = 0;
  static const int leftOffset = 56;
  static const int partnerOffset = 112;
  static const int rightOffset = 168;
  static const int contextOffset = 224;
  static const int contextSize = 8;
  static const int size = 232;

  /// Call flags `[grand, tichu]` for me, partner, left, right.
  static List<double> context(GameSnapshot snapshot, String playerId) {
    final table = TableRelationships(snapshot, playerId);
    final out = <double>[];
    for (final id in [
      playerId,
      table.partnerId,
      table.playerBySeat(table.leftSeat()).id,
      table.playerBySeat(table.rightSeat()).id,
    ]) {
      final call = id == null ? null : snapshot.scoreState.tichuCalls[id];
      out
        ..add(call == TichuCall.grandTichu ? 1.0 : 0.0)
        ..add(call == TichuCall.tichu ? 1.0 : 0.0);
    }
    return out;
  }

  /// Bomb-safety convention shared with the heuristic: normal cards with an
  /// odd rank go to the left opponent, even ranks to the right (specials go
  /// anywhere). Partners both follow it, so an opponent never receives two
  /// cards of the same rank from us.
  static bool allowedLeft(Card c) => !_isNormal(c) || c.value.toInt().isOdd;
  static bool allowedRight(Card c) => !_isNormal(c) || c.value.toInt().isEven;

  /// Strength order for passing: Dog 0, Mahjong 1, 2..A, Phoenix 15,
  /// Dragon 16.
  static int passStrength(Card c) => switch (c.face) {
    CardFace.dog => 0,
    CardFace.mahJong => 1,
    CardFace.phoenix => 15,
    CardFace.dragon => 16,
    _ => faceRank(c.face),
  };

  /// The sensible passes of [hand] as (left, partner, right) hand indices:
  /// one of the five strongest cards or the Dog to the partner, one of the
  /// five weakest cards each opponent may receive under the bomb-safety
  /// convention to the opponents. Training labels and the net's choice both
  /// use this set (about 150 of the 2184 assignments).
  ///
  /// [extended] also lets the partner receive one of the two weakest normal
  /// cards (a hand going for Tichu keeps its strength).
  static List<(int, int, int)> candidates(
    List<Card> hand, {
    bool extended = false,
  }) {
    final order = List<int>.generate(hand.length, (i) => i)
      ..sort((a, b) => passStrength(hand[a]).compareTo(passStrength(hand[b])));
    final partner = <int>{
      ...order.reversed.take(5),
      ...order.where((i) => hand[i].face == CardFace.dog),
      if (extended) ...order.where((i) => _isNormal(hand[i])).take(2),
    };
    final left = order.where((i) => allowedLeft(hand[i])).take(5);
    final right = order.where((i) => allowedRight(hand[i])).take(5);
    return [
      for (final p in partner)
        for (final l in left)
          if (l != p)
            for (final r in right)
              if (r != p && r != l) (l, p, r),
    ];
  }

  static bool _isNormal(Card c) =>
      c.face != CardFace.dragon &&
      c.face != CardFace.phoenix &&
      c.face != CardFace.dog &&
      c.face != CardFace.mahJong;

  /// Full feature vector (used for logging and tests; inference uses the
  /// incremental path in [NnSchupfStrategy]).
  static Float64List encode({
    required List<Card> hand,
    required Card toLeft,
    required Card toPartner,
    required Card toRight,
    required List<double> context,
  }) {
    final f = Float64List(size);
    for (final c in hand) {
      f[handOffset + cardSlot(c)] = 1;
    }
    f[leftOffset + cardSlot(toLeft)] = 1;
    f[partnerOffset + cardSlot(toPartner)] = 1;
    f[rightOffset + cardSlot(toRight)] = 1;
    for (var i = 0; i < SchupfFeatures.contextSize; i++) {
      f[contextOffset + i] = context[i];
    }
    return f;
  }
}

/// Schupf decisions from a learned value network Q(hand, pass).
///
/// Scores every assignment of three distinct hand cards to (left, partner,
/// right) — 14·13·12 = 2184 candidates — and picks the one with the highest
/// predicted round point difference. The hand/context part of the first
/// layer is computed once; each candidate only adds three weight columns.
/// Only [SchupfFeatures.candidates] are scored (the passes it was trained
/// on).
class NnSchupfStrategy implements SchupfStrategy {
  final Mlp network;

  /// Score [SchupfFeatures.candidates] with `extended: true` (the net must
  /// have been trained on such labels, `headless --schupf-extended`).
  final bool extended;

  /// Partner-passing convention: the best candidate that keeps it is
  /// passed (any candidate when none does or it is off).
  final PartnerConvention convention;

  /// Scores the candidate passes; null = in Dart ([MlpColumnScorer]).
  /// The headless runner passes the native kernel's.
  late final ColumnScorer _scorer = scorer ?? MlpColumnScorer(network);
  final ColumnScorer? scorer;

  NnSchupfStrategy({
    required this.network,
    this.extended = false,
    this.convention = PartnerConvention.none,
    this.scorer,
  }) {
    if (network.inputSize != SchupfFeatures.size) {
      throw ArgumentError.value(
        network.inputSize,
        'network.inputSize',
        'Schupf network must take ${SchupfFeatures.size} inputs. '
            'Retrain with rl/schupf_train.py.',
      );
    }
  }

  /// The hand index of the card a Grand Tichu partner receives: the
  /// strongest by [SchupfFeatures.passStrength] (never the Dog, the
  /// weakest).
  static int strongestForGrandPartner(List<Card> hand) {
    var best = 0;
    for (var i = 1; i < hand.length; i++) {
      if (SchupfFeatures.passStrength(hand[i]) >
          SchupfFeatures.passStrength(hand[best])) {
        best = i;
      }
    }
    return best;
  }

  @override
  Future<SchupfAction> selectSchupfCards(
    GameSnapshot snapshot,
    String playerId,
  ) async {
    final hand = List<Card>.from(snapshot.hands[playerId] ?? const <Card>[]);
    if (hand.length < 3) {
      throw StateError('Not enough cards to schupf.');
    }

    final base = Float64List(SchupfFeatures.size);
    for (final c in hand) {
      base[SchupfFeatures.handOffset + cardSlot(c)] = 1;
    }
    final ctx = SchupfFeatures.context(snapshot, playerId);
    for (var i = 0; i < SchupfFeatures.contextSize; i++) {
      base[SchupfFeatures.contextOffset + i] = ctx[i];
    }
    final pre = network.firstLayerPreActivation(base);
    final slots = [for (final c in hand) cardSlot(c)];
    final table = TableRelationships(snapshot, playerId);
    final calls = snapshot.scoreState.tichuCalls;
    final partnerCall = calls[table.partnerId] ?? TichuCall.none;
    // A human partner does not read the convention: no signal for them.
    final partnerIsBot = snapshot.players.any(
      (p) => p.id == table.partnerId && p.type == PlayerType.automated,
    );
    final useConvention =
        partnerIsBot &&
        convention.appliesTo(calls[playerId] ?? TichuCall.none, partnerCall);
    final candidates = SchupfFeatures.candidates(hand, extended: extended);
    if (useConvention) {
      candidates.addAll(_conformingExtras(hand, candidates));
    }
    final columns = Int32List(candidates.length * 3);
    for (var i = 0; i < candidates.length; i++) {
      final (l, p, r) = candidates[i];
      columns[i * 3] = SchupfFeatures.leftOffset + slots[l];
      columns[i * 3 + 1] = SchupfFeatures.partnerOffset + slots[p];
      columns[i * 3 + 2] = SchupfFeatures.rightOffset + slots[r];
    }
    final values = Float64List(candidates.length);
    _scorer.scoreColumns(pre, columns, 3, candidates.length, values);

    // A partner who called Grand Tichu gets our strongest card (not the
    // Dog), whatever the net prefers: such deals are rare in its training
    // data and it undervalues the high cards for them. It is always a
    // candidate (one of the five strongest); the net picks the rest.
    final grandGift = partnerCall == TichuCall.grandTichu
        ? strongestForGrandPartner(hand)
        : null;
    var best = double.negativeInfinity;
    var bestL = 0;
    var bestP = 1;
    var bestR = 2;
    var bestConforming = false;
    for (var i = 0; i < candidates.length; i++) {
      final (l, p, r) = candidates[i];
      if (grandGift != null && p != grandGift) continue;
      final q = values[i];
      final conforming =
          useConvention &&
          convention.conforms(hand, hand[p], toOpponents: [hand[l], hand[r]]);
      // A conforming pass beats every other one.
      if (bestConforming && !conforming) continue;
      if (q > best || (conforming && !bestConforming)) {
        bestConforming = conforming;
        best = q;
        bestL = l;
        bestP = p;
        bestR = r;
      }
    }

    return SchupfAction(
      playerId: playerId,
      toLeft: hand[bestL],
      toPartner: hand[bestP],
      toRight: hand[bestR],
    );
  }

  /// Passes that keep [convention] with partner cards outside
  /// [candidates] (whose partner cards may all break it): each other card
  /// of [hand], with the opponent cards of the first candidate it conforms
  /// with (the net scores them all).
  List<(int, int, int)> _conformingExtras(
    List<Card> hand,
    List<(int, int, int)> candidates,
  ) {
    final partnerCards = {for (final (_, p, _) in candidates) p};
    final extras = <int, (int, int, int)>{};
    for (var p = 0; p < hand.length; p++) {
      if (partnerCards.contains(p)) continue;
      for (final (l, _, r) in candidates) {
        if (l != p &&
            r != p &&
            convention.conforms(
              hand,
              hand[p],
              toOpponents: [hand[l], hand[r]],
            )) {
          extras[p] = (l, p, r);
          break;
        }
      }
    }
    return extras.values.toList();
  }
}
