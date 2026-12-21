import 'dart:math' as math;
import 'dart:typed_data';

import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/hand_shape.dart';
import 'package:tichu/agents/table_relationships.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/scoring/score_data.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/game/turn/tichu_data.dart';

part 'turn_scorer_helpers.dart';

/// Weights of the [TurnScorer] terms. Every term was kept because removing
/// it measurably loses points (exact rollout values, see
/// `lib/agents/ai_strategy.md`).
class PolicyWeights {
  /// Leading: prefer low plays.
  final double lowLeadPreference;

  /// Penalty per Ace / Phoenix / Dragon spent on a trick we are not sure to
  /// take from an opponent.
  final double controlPreservation;

  /// Early (9+ cards): penalty per King / Ace / Phoenix / Dragon spent,
  /// scaled down on tricks with points.
  final double avoidHighBurn;

  /// Bonus per unpaired low card (<= 7) the play gets rid of.
  final double sheddingRiskyLowSingle;

  /// Bonus per card played.
  final double comboEfficiency;

  /// An opponent has 4 cards or fewer: bonus for a play nobody can beat.
  final double unbeatableLine;

  /// An opponent has 1 card: prefer multi-card plays, avoid singles.
  final double preferMultiCardWhenOpponentLow;
  final double avoidSingleWhenOpponentLow;

  /// Penalty per point (5 / 10 / K) of my own cards played into a trick I
  /// am not sure to win.
  final double pointGift;

  /// Penalty per extra play a move adds to the hand's plays-to-go-out
  /// (breaking a straight / pair / full house).
  final double planEfficiency;

  const PolicyWeights({
    this.lowLeadPreference = 2,
    this.controlPreservation = 6,
    this.avoidHighBurn = 4,
    this.sheddingRiskyLowSingle = 2,
    this.comboEfficiency = 2,
    this.unbeatableLine = 2.5,
    this.preferMultiCardWhenOpponentLow = 4,
    this.avoidSingleWhenOpponentLow = 4,
    this.pointGift = 0.15,
    this.planEfficiency = 2.5,
  });

  /// These weights with the named [overrides] applied (A/B testing; names
  /// are the field names).
  PolicyWeights withOverrides(Map<String, double> overrides) {
    if (overrides.isEmpty) return this;
    final v = <String, double>{
      'lowLeadPreference': lowLeadPreference,
      'controlPreservation': controlPreservation,
      'avoidHighBurn': avoidHighBurn,
      'sheddingRiskyLowSingle': sheddingRiskyLowSingle,
      'comboEfficiency': comboEfficiency,
      'unbeatableLine': unbeatableLine,
      'preferMultiCardWhenOpponentLow': preferMultiCardWhenOpponentLow,
      'avoidSingleWhenOpponentLow': avoidSingleWhenOpponentLow,
      'pointGift': pointGift,
      'planEfficiency': planEfficiency,
    };
    for (final e in overrides.entries) {
      if (!v.containsKey(e.key)) {
        throw ArgumentError('Unknown scorer weight: ${e.key}');
      }
      v[e.key] = e.value;
    }
    return PolicyWeights(
      lowLeadPreference: v['lowLeadPreference']!,
      controlPreservation: v['controlPreservation']!,
      avoidHighBurn: v['avoidHighBurn']!,
      sheddingRiskyLowSingle: v['sheddingRiskyLowSingle']!,
      comboEfficiency: v['comboEfficiency']!,
      unbeatableLine: v['unbeatableLine']!,
      preferMultiCardWhenOpponentLow: v['preferMultiCardWhenOpponentLow']!,
      avoidSingleWhenOpponentLow: v['avoidSingleWhenOpponentLow']!,
      pointGift: v['pointGift']!,
      planEfficiency: v['planEfficiency']!,
    );
  }
}

class TurnScorer {
  final PolicyWeights weights;

  const TurnScorer({this.weights = const PolicyWeights()});

  double scoreTurn(
    GameSnapshot snapshot,
    String playerId,
    TichuTurn play,
    DeckState deck,
    List<Card> hand,
  ) => prepare(snapshot, playerId, deck, hand).score(play);

  /// The scorer of the plays of one decision: what does not depend on the
  /// play is worked out once.
  PlayScoring prepare(
    GameSnapshot snapshot,
    String playerId,
    DeckState deck,
    List<Card> hand,
  ) => TurnScoring._(this, snapshot, playerId, deck, hand);
}

/// Scores of the plays of one decision ([TurnScorer.prepare]).
abstract interface class PlayScoring {
  /// The score of [play]: higher is better.
  double score(TichuTurn play);
}

/// [TurnScorer.scoreTurn] for the plays of one position ([score]).
class TurnScoring implements PlayScoring {
  TurnScoring._(
    this._scorer,
    GameSnapshot snapshot,
    String playerId,
    DeckState deck,
    this._hand,
  ) : _knowledge = CardKnowledge.of(snapshot, playerId),
      _isLeading =
          deck.turn.type == TurnType.empty ||
          deck.turn.type == TurnType.none ||
          deck.turn.type == TurnType.dog,
      _handSlots = [
        for (final c in _hand)
          if (cardSlot(c) >= 0) cardSlot(c),
      ] {
    final table = TableRelationships(snapshot, playerId);
    // Points of the whole trick so far (not just the top combination).
    _trickPoints = _isLeading
        ? 0
        : math.max(snapshot.trickPoints, pointsForCards(deck.turn.cards));
    final winnerId = deck.currentWinner.isNotEmpty
        ? deck.currentWinner
        : snapshot.lastPlayedBy;
    _opponentWinning =
        !_isLeading && winnerId != null && table.isOpponent(winnerId);
    _opponentTichuNearFinish = _opponentTichuNearFinishWinningTrick(
      snapshot,
      table,
      winnerId,
    );
    for (final player in table.opponents) {
      final count = (snapshot.hands[player.id] ?? const <Card>[]).length;
      if (count > 0 && count < 5) _opponentLow = true;
      if (count == 1) _opponentAtOne = true;
    }
    for (final c in _hand) {
      if (_isCounted(c.face)) _faceCounts[c.face.index]++;
    }
    _lowSingletons = _countLowSingletons(_faceCounts);
    _estPlays = HandShape.fromSlots(_handSlots).estPlays;
  }

  final TurnScorer _scorer;
  final List<Card> _hand;
  final CardKnowledge _knowledge;
  final bool _isLeading;
  final List<int> _handSlots;
  late final int _trickPoints;
  late final bool _opponentWinning;
  late final bool _opponentTichuNearFinish;
  var _opponentLow = false;
  var _opponentAtOne = false;

  /// Cards per face of the hand but the Phoenix, Dragon and Dog.
  final Uint8List _faceCounts = Uint8List(CardFace.values.length);
  late final int _lowSingletons;

  /// [HandShape.estPlays] of the hand.
  late final int _estPlays;

  PolicyWeights get _weights => _scorer.weights;

  @override
  double score(TichuTurn play) {
    final weights = _weights;
    if (play.cards.length == _hand.length) {
      return 1000;
    }

    var score = 0.0;
    // Wins the trick for sure (bombs aside): spending high cards on it is
    // not a waste, it converts them into a guaranteed trick and the lead.
    final unbeatable = _knowledge.isUnbeatable(play);
    final sureWin = play.type != TurnType.bomb && unbeatable;

    final isEarly = _hand.length >= 9;

    const maxValue = 25.0;
    final lowValueFactor = (maxValue - play.value) / maxValue;

    if (_isLeading) {
      score += weights.lowLeadPreference * lowValueFactor;
    }

    score += weights.comboEfficiency * play.cards.length;

    // Control cards (Dragon, Phoenix, Ace) and high cards (also the King).
    var controlCount = 0;
    var highCount = 0;
    for (final card in play.cards) {
      switch (card.face) {
        case CardFace.dragon || CardFace.phoenix || CardFace.ace:
          controlCount++;
          highCount++;
        case CardFace.king:
          highCount++;
        case _:
      }
    }
    final sureCapture = sureWin && _opponentWinning;

    if (controlCount > 0 && !sureCapture) {
      score -= weights.controlPreservation * controlCount;
    }

    if (isEarly && !sureCapture) {
      final pointFactor = (_trickPoints / 25).clamp(0, 1).toDouble();
      if (highCount > 0) {
        score -= weights.avoidHighBurn * highCount * (1 - pointFactor);
      }
    }

    // Don't feed own point cards into a trick we are not sure to win
    // (unless an opponent who called Tichu is about to go out with it).
    if (!sureWin && !_opponentTichuNearFinish) {
      final ownPoints = pointsForCards(play.cards);
      if (ownPoints > 0) score -= weights.pointGift * ownPoints;
    }

    if (weights.planEfficiency != 0) {
      score -= weights.planEfficiency * _planCost(play);
    }

    final deltaSingles = _lowSingletons - _lowSingletonsAfter(play);
    if (deltaSingles != 0) {
      score += weights.sheddingRiskyLowSingle * deltaSingles;
    }

    if (_opponentLow && (play.type == TurnType.bomb || unbeatable)) {
      score += weights.unbeatableLine;
    }

    if (_opponentAtOne) {
      if (play.cards.length >= 2) {
        score += weights.preferMultiCardWhenOpponentLow;
      } else if (play.type == TurnType.single) {
        score -= weights.avoidSingleWhenOpponentLow;
      }
    }

    return score;
  }
}
