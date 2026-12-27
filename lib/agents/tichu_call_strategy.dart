import 'dart:async';

import 'package:tichu/agents/hand_shape.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/game/turn/tichu_data.dart';

abstract interface class TichuCallStrategy {
  Future<bool> shouldCallGrandTichu(GameSnapshot snapshot, String playerId);
  FutureOr<bool> shouldCallTichu(GameSnapshot snapshot, String playerId);

  /// Tichu call before passing cards (14 cards seen, nothing exchanged yet).
  /// Calling early tells the partner to support, e.g. with a strong pass.
  Future<bool> shouldCallTichuBeforeSchupf(
    GameSnapshot snapshot,
    String playerId,
  );
}

/// The heuristic's calls, fitted to TichuBot's call heads
/// (github.com/yDiffraction/TichuBot, `ppo_r4_2800`, a PPO self-play
/// policy that beats v11 at duplicate): Grand Tichu when [grandStrength]
/// reaches [grandThreshold], never before the schupf, and Tichu when
/// [tichuStrength] reaches a threshold. Never a call of either kind when
/// the partner called Grand Tichu.
class DefaultTichuCallStrategy implements TichuCallStrategy {
  /// The thresholds this strategy calls at (the fitted constants by
  /// default; headless `--tichu-threshold` etc. for experiments).
  final double tichuThreshold;
  final double tichuThresholdVsCall;
  final double grandTichuThreshold;

  const DefaultTichuCallStrategy({
    this.tichuThreshold = strengthThreshold,
    this.tichuThresholdVsCall = strengthThresholdVsCall,
    this.grandTichuThreshold = grandThreshold,
  });

  @override
  Future<bool> shouldCallTichuBeforeSchupf(
    GameSnapshot snapshot,
    String playerId,
  ) async => false;

  @override
  Future<bool> shouldCallGrandTichu(
    GameSnapshot snapshot,
    String playerId,
  ) async =>
      !partnerCalledGrand(snapshot, playerId) &&
      grandMargin(snapshot, playerId) >= 0;

  /// [grandStrength] of [playerId]'s first eight cards above
  /// [grandTichuThreshold], the strength the heuristic calls Grand Tichu
  /// at.
  double grandMargin(GameSnapshot snapshot, String playerId) =>
      grandStrength(snapshot.hands[playerId] ?? const <Card>[]) -
      grandTichuThreshold;

  /// Whether [playerId]'s partner called Grand Tichu: then the team plays
  /// for that call and the player never calls.
  static bool partnerCalledGrand(GameSnapshot snapshot, String playerId) {
    final mySeat = snapshot.players.firstWhere((p) => p.id == playerId).seat;
    return snapshot.players.any(
      (p) =>
          p.seat == (mySeat + 2) % 4 &&
          snapshot.scoreState.tichuCalls[p.id] == TichuCall.grandTichu,
    );
  }

  /// Call Grand Tichu at this [grandStrength]: Dragon + Phoenix, either of
  /// them with two Aces or with an Ace and a King. TichuBot's Grand head
  /// calls those hands 100 %, 100 % and 59-81 % of the time; the Dragon or
  /// Phoenix with one Ace alone 37 %, three Aces 21 % (64,000 hands of
  /// eight cards).
  static const double grandThreshold = 4.5;

  /// Grand Tichu strength of the first eight cards: Dragon and Phoenix 3,
  /// Ace 1, King 1/2.
  static double grandStrength(List<Card> hand) {
    double n(CardFace f) => hand.where((c) => c.face == f).length.toDouble();
    return 3.0 * n(CardFace.dragon) +
        3.0 * n(CardFace.phoenix) +
        n(CardFace.ace) +
        0.5 * n(CardFace.king);
  }

  @override
  FutureOr<bool> shouldCallTichu(GameSnapshot snapshot, String playerId) =>
      !partnerCalledGrand(snapshot, playerId) &&
      tichuMargin(snapshot, playerId) >= 0;

  /// [tichuStrength] of [playerId]'s hand above the threshold the
  /// heuristic calls at: [tichuThresholdVsCall] when an opponent already
  /// called (calling against a call rarely pays: it needs a stronger hand,
  /// but is not forbidden), [tichuThreshold] otherwise.
  double tichuMargin(GameSnapshot snapshot, String playerId) {
    final hand = snapshot.hands[playerId] ?? const <Card>[];
    final mySeat = snapshot.players.firstWhere((q) => q.id == playerId).seat;
    final opponentCalled = snapshot.players.any(
      (p) =>
          p.id != playerId &&
          p.seat % 2 != mySeat % 2 &&
          (snapshot.scoreState.tichuCalls[p.id] ?? TichuCall.none) !=
              TichuCall.none,
    );
    return tichuStrength(hand) -
        (opponentCalled ? tichuThresholdVsCall : tichuThreshold);
  }

  /// TichuBot's Tichu head calls at about this [tichuStrength] (17.9 % of
  /// the hands at the first play; the fit agrees with 91.6 % of its
  /// decisions on 58,065 hands).
  static const double strengthThreshold = 0.08;

  /// Threshold when an opponent already called (TichuBot's head: an
  /// opponent's Grand Tichu weighs -0.28).
  static const double strengthThresholdVsCall = 0.36;

  /// How likely [hand] goes out first: sure trick-winners (to take the lead
  /// back) against the number of plays the hand needs to go out, weighed as
  /// TichuBot's Tichu head weighs them (a logistic fit, Dragon = 1):
  ///
  ///   winners = Dragon 1.0 + Phoenix 0.65 + 0.35 per Ace + 0.5 per bomb
  ///             + 0.12 per King + Mah Jong 0.26
  ///   strength = winners - 0.23 * plays-to-go-out - 0.55 if holding the Dog
  static double tichuStrength(List<Card> hand) {
    final shape = HandShape.fromCards(hand);
    double count(CardFace f) =>
        hand.where((c) => c.face == f).length.toDouble();
    final winners =
        count(CardFace.dragon) +
        0.65 * count(CardFace.phoenix) +
        0.35 * count(CardFace.ace) +
        0.5 * shape.bombs +
        0.12 * count(CardFace.king) +
        0.26 * count(CardFace.mahJong);
    return winners - 0.23 * shape.estPlays - 0.55 * count(CardFace.dog);
  }

  /// Whether [hand] is strong enough to call Tichu (no opponent call). Also
  /// used before the exchange to decide whether to keep strong cards.
  bool isTichuHand(List<Card> hand) => tichuStrength(hand) >= tichuThreshold;
}
