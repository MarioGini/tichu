import 'dart:math';
import 'dart:typed_data';

import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/nn/policy_sampling.dart';
import 'package:tichu/agents/schupf_strategy.dart';
import 'package:tichu/agents/table_relationships.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// The schupf net (`rl/schupf_calls/schupf_net_train.py`): a policy that
/// may pass any card of the hand to anyone. It scores every card for the
/// left opponent, the partner and the right opponent; the best card is
/// taken for each in that order. Unlike `NnSchupfStrategy` and
/// `RuleSchupfStrategy` it is not bound to odd cards left and even ones right, nor to
/// a high card for the partner, so its partner cannot rely on either.
class SchupfNet implements SchupfStrategy {
  static const int _deck = 56;
  static const int _suits = 4;
  static const int _ranks = 13;
  static const int _slots = 3;

  /// Inputs: the hand (56), who called (Grand) Tichu (me, left, partner,
  /// right) and per rank whether the hand holds at least two, three and
  /// four of it.
  static const int inputs = _deck + 4 + 3 * _ranks;

  /// Outputs: a score per card for left, partner, right.
  static const int outputs = _slots * _deck;

  final Mlp network;

  /// Whether [network] has the schupf net's shape.
  static bool fits(Mlp network) =>
      network.layerSizes.first == inputs && network.layerSizes.last == outputs;

  SchupfNet(this.network) {
    if (!fits(network)) {
      throw ArgumentError.value(
        network.layerSizes,
        'network.layerSizes',
        'The schupf net has $inputs inputs and $outputs outputs.',
      );
    }
  }

  static Float64List features(
    List<Card> hand,
    GameSnapshot snapshot,
    String playerId,
  ) {
    final f = Float64List(inputs);
    final counts = List<int>.filled(_ranks, 0);
    for (final card in hand) {
      final slot = cardSlot(card);
      f[slot] = 1;
      if (slot < _suits * _ranks) counts[slot % _ranks]++;
    }
    final table = TableRelationships(snapshot, playerId);
    for (var offset = 0; offset < 4; offset++) {
      final id = table.playerBySeat((table.mySeat + offset) % 4).id;
      final call = snapshot.scoreState.tichuCalls[id] ?? TichuCall.none;
      if (call != TichuCall.none) f[_deck + offset] = 1;
    }
    for (var rank = 0; rank < _ranks; rank++) {
      for (var least = 2; least <= counts[rank]; least++) {
        f[_deck + 4 + (least - 2) * _ranks + rank] = 1;
      }
    }
    return f;
  }

  @override
  Future<SchupfAction> selectSchupfCards(
    GameSnapshot snapshot,
    String playerId,
  ) async => _choose(
    snapshot,
    playerId,
    (scores) => scores.indexOf(scores.reduce(max)),
  );

  /// Passes drawn from the net's own probabilities at [temperature] (above
  /// 1: more varied), to try out against each other. Repeats are possible.
  List<SchupfAction> draw(
    GameSnapshot snapshot,
    String playerId, {
    required int count,
    required double temperature,
    required Random random,
  }) {
    final sampling = PolicySampling(temperature: temperature, random: random);
    return [
      for (var i = 0; i < count; i++)
        _choose(snapshot, playerId, sampling.draw),
    ];
  }

  /// [pick] chooses among the cards still in hand, given their scores, for
  /// left, partner and right in turn.
  SchupfAction _choose(
    GameSnapshot snapshot,
    String playerId,
    int Function(List<double> scores) pick,
  ) {
    final hand = List<Card>.of(snapshot.hands[playerId] ?? const []);
    if (hand.length < _slots) {
      throw StateError('Not enough cards to schupf.');
    }
    final scores = network.predictAll(features(hand, snapshot, playerId));
    Card take(int slot) => hand.removeAt(
      pick([for (final c in hand) scores[slot * _deck + cardSlot(c)]]),
    );
    final left = take(0);
    final partner = take(1);
    final right = take(2);
    return SchupfAction(
      playerId: playerId,
      toLeft: left,
      toPartner: partner,
      toRight: right,
    );
  }
}
