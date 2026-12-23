import 'dart:math';
import 'dart:typed_data';

import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/hand_dealer.dart';
import 'package:tichu/agents/nn/belief_transformer.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/nn/move_encoder.dart';
import 'package:tichu/agents/nn/safetensors.dart';
import 'package:tichu/agents/nn/value_transformer.dart';
import 'package:tichu/game/game_snapshot.dart';

/// Card-location model (`rl/value/belief_train.py`): for every card the decider
/// cannot see, the probability that the left opponent, the partner or the
/// right opponent holds it, from the decider's state features.
class BeliefModel {
  /// Its raw outputs for a player of a snapshot.
  final List<double> Function(GameSnapshot snapshot, String playerId) _outputs;
  final int _outputCount;

  BeliefModel(Mlp network)
    : tokens = null,
      _outputCount = network.layerSizes.last,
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

  /// The tokens of a transformer net ([BeliefTokens]), null for an MLP.
  final BeliefTokens Function(GameSnapshot snapshot, String playerId)? tokens;

  BeliefModel.transformer(BeliefTransformer net)
    : tokens = ((snapshot, playerId) {
        final (out, tokens) = net.run(
          encodeStateFeatures(snapshot: snapshot, playerId: playerId),
          encodeMoves(snapshot, playerId),
        );
        return BeliefTokens(tokens, out);
      }),
      _outputCount = _marginals + net.structureCount,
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
    double sigmoid(double x) => _grid(1 / (1 + exp(-x)));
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
    return [for (final x in e) _grid(x / z)];
  }

  /// Rounded to a multiple of 2^-30: `exp` differs in the last bit
  /// between the Dart VM and JavaScript, and the search deals its worlds
  /// from these values, so without rounding the web's bots drifted from
  /// the native ones (the ones the duels measure) after a few dozen moves.
  static double _grid(double p) => (p * _scale).roundToDouble() / _scale;
  static const double _scale = 1073741824;
}

/// The belief net's structure heads (`rl/value/belief_train.py --structure`):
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
