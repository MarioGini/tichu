import 'dart:math';
import 'dart:typed_data';

import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/hand_dealer.dart';
import 'package:tichu/agents/matched_dealer.dart' show UnseenCards;
import 'package:tichu/agents/nn/belief_transformer.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/nn/move_encoder.dart';
import 'package:tichu/agents/nn/safetensors.dart';
import 'package:tichu/agents/nn/value_transformer.dart';
import 'package:tichu/game/game_snapshot.dart';

/// Card-location model (`rl/belief/belief_train.py`): for every card the decider
/// cannot see, the probability that the left opponent, the partner or the
/// right opponent holds it, from the decider's state features.
class BeliefModel {
  /// Its raw outputs for a player of a snapshot.
  final List<double> Function(GameSnapshot snapshot, String playerId) _outputs;
  final int _outputCount;

  /// Deals the cards a player of a snapshot cannot see as whole hands, for
  /// `WorldSampler.hands`; null when the net has no [HandHead].
  final HandDealer Function(
    GameSnapshot snapshot,
    String playerId,
    UnseenCards unseen,
  )?
  handDealer;

  BeliefModel(Mlp network)
    : _outputCount = network.layerSizes.last,
      handDealer = null,
      _outputs = ((snapshot, playerId) => network.predictAll(
        encodeStateFeatures(snapshot: snapshot, playerId: playerId),
      )) {
    if (network.inputSize != stateFeatureCount) {
      throw ArgumentError.value(
        network.inputSize,
        'network.inputSize',
        'Belief net must take the $stateFeatureCount state features.',
      );
    }
  }

  BeliefModel.transformer(BeliefTransformer net, {HandHead? hands})
    : _outputCount = _marginals + net.structureCount,
      handDealer = hands == null
          ? null
          : ((snapshot, playerId, unseen) => hands.dealer(
              net.run(
                encodeStateFeatures(snapshot: snapshot, playerId: playerId),
                encodeMoves(snapshot, playerId),
              ),
              unseen,
            )),
      _outputs = ((snapshot, playerId) => net.outputs(
        encodeStateFeatures(snapshot: snapshot, playerId: playerId),
        encodeMoves(snapshot, playerId),
      ));

  /// The belief net in [bytes], an MLP or a transformer, whose encoder
  /// layers [encoder] runs (null: the Dart layers).
  factory BeliefModel.fromSafetensorsBytes(
    Uint8List bytes, {
    TokenEncoderFactory? encoder,
  }) {
    final file = Safetensors.parse(bytes);
    if (file.metadata['kind'] != BeliefTransformer.kind) {
      return BeliefModel(Mlp.fromSafetensorsBytes(bytes).$1);
    }
    return BeliefModel.transformer(
      BeliefTransformer.read(file, encoder: encoder),
      hands: HandHead.read(file),
    );
  }

  static const int _marginals = CardKnowledge.slotCount * 3;

  /// Whether the net has the structure heads ([BeliefStructure],
  /// `belief_train.py --structure`) after its marginals.
  bool get hasStructure =>
      _outputCount >= _marginals + BeliefStructure.outputCount;

  /// `p[slot][k]` for card slot 0..55 and k = 0 left opponent, 1 partner,
  /// 2 right opponent (softmax of the net's 56 x 3 logits).
  List<List<double>> holderProbabilities(
    GameSnapshot snapshot,
    String playerId,
  ) => predict(snapshot, playerId).$1;

  /// [holderProbabilities] and, when the net has them, the structure heads.
  (List<List<double>>, BeliefStructure?) predict(
    GameSnapshot snapshot,
    String playerId,
  ) {
    final out = _outputs(snapshot, playerId);
    final holders = [
      for (var slot = 0; slot < CardKnowledge.slotCount; slot++)
        _softmax([out[slot * 3], out[slot * 3 + 1], out[slot * 3 + 2]]),
    ];
    if (!hasStructure) return (holders, null);
    const at = _marginals;
    double sigmoid(double x) => roundOdds(1 / (1 + exp(-x)));
    const classes = BeliefStructure.highCardClasses;
    return (
      holders,
      BeliefStructure(
        fourOfAKind: [for (var k = 0; k < 3; k++) sigmoid(out[at + k])],
        straightFlush: [for (var k = 0; k < 3; k++) sigmoid(out[at + 3 + k])],
        highCards: [
          for (var k = 0; k < 3; k++)
            _softmax([
              for (var c = 0; c < classes; c++) out[at + 6 + k * classes + c],
            ]),
        ],
      ),
    );
  }

  static List<double> _softmax(List<double> logits) {
    final m = logits.reduce(max);
    final e = [for (final x in logits) exp(x - m)];
    final z = e.reduce((a, b) => a + b);
    return [for (final x in e) roundOdds(x / z)];
  }
}

/// [p] rounded to a multiple of 2^-30: `exp` differs in the last bit between
/// the Dart VM and JavaScript, and the search deals its worlds from these
/// values, so without rounding the web's bots drifted from the native ones
/// (the ones the duels measure) after a few dozen moves.
double roundOdds(double p) => (p * _scale).roundToDouble() / _scale;
const double _scale = 1073741824;

/// The belief net's structure heads (`rl/belief/belief_train.py --structure`):
/// what the per-card marginals miss about whole hands. Per seat k (0 left
/// opponent, 1 partner, 2 right opponent).
class BeliefStructure {
  /// Outputs after the 168 marginals: four-of-a-kind (3), straight flush
  /// (3), high-card count (3 x [highCardClasses]).
  static const int outputCount = 6 + 3 * highCardClasses;

  /// High cards are the four Aces, the Phoenix and the Dragon: 0..6.
  static const int highCardClasses = 7;

  /// P(seat k holds a four-of-a-kind bomb).
  final List<double> fourOfAKind;

  /// P(seat k holds a straight-flush bomb).
  final List<double> straightFlush;

  /// `highCards[k][n]`: P(seat k holds n high cards).
  final List<List<double>> highCards;

  const BeliefStructure({
    required this.fourOfAKind,
    required this.straightFlush,
    required this.highCards,
  });
}
