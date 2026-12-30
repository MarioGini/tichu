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

/// Card-location model (`rl/value/belief_train.py`): for every card the decider
/// cannot see, the probability that the left opponent, the partner or the
/// right opponent holds it, from the decider's state features.
class BeliefModel {
  /// Its raw outputs for a player of a snapshot.
  final List<double> Function(GameSnapshot snapshot, int seat) _outputs;
  final int _outputCount;

  /// Deals the cards a player of a snapshot cannot see as whole hands, for
  /// `WorldSampler.hands`; null when the net has no [HandHead].
  final HandDealer Function(
    GameSnapshot snapshot,
    int seat,
    UnseenCards unseen,
  )?
  handDealer;

  BeliefModel(Mlp network)
    : _outputCount = network.layerSizes.last,
      handDealer = null,
      _outputs = ((snapshot, seat) => network.predictAll(
        encodeStateFeatures(snapshot: snapshot, seat: seat),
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
          : ((snapshot, seat, unseen) => hands.dealer(
              net.run(
                encodeStateFeatures(snapshot: snapshot, seat: seat),
                encodeMoves(snapshot, seat),
              ),
              unseen,
            )),
      _outputs = ((snapshot, seat) => net.outputs(
        encodeStateFeatures(snapshot: snapshot, seat: seat),
        encodeMoves(snapshot, seat),
      ));

  /// The belief net in [bytes], an MLP or a transformer, whose encoder
  /// layers [encoder] runs (null: the Dart layers).
  factory BeliefModel.fromSafetensorsBytes(
    Uint8List bytes, {
    TokenEncoderFactory? encoder,
  }) => BeliefModel.fromSafetensors(Safetensors.parse(bytes), encoder: encoder);

  /// The belief net in [file], as [BeliefModel.fromSafetensorsBytes].
  factory BeliefModel.fromSafetensors(
    Safetensors file, {
    TokenEncoderFactory? encoder,
  }) {
    if (file.metadata['kind'] != BeliefTransformer.kind) {
      return BeliefModel(Mlp.fromSafetensors(file).$1);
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
  List<List<double>> holderProbabilities(GameSnapshot snapshot, int seat) =>
      predict(snapshot, seat).$1;

  /// How many numbers [playInputs] gives.
  static const int playInputCount = _marginals;

  /// What a play net with belief inputs reads after the state features:
  /// [holderProbabilities], slot by slot, but 0 for the cards the decider
  /// sees and certain for those they passed (the net does not learn them).
  Float64List playInputs(GameSnapshot snapshot, int seat) {
    final holders = holderProbabilities(snapshot, seat);
    final unseen = CardKnowledge.of(snapshot, seat).unseen;
    final out = Float64List(playInputCount);
    for (var slot = 0; slot < CardKnowledge.slotCount; slot++) {
      if (unseen.contains(cardOfSlot(slot))) {
        out.setAll(slot * 3, holders[slot]);
      }
    }
    if (snapshot.schupf[seat] case final pass?) {
      for (final (holder, card) in pass.cards.indexed) {
        if (!unseen.contains(card)) continue;
        final at = cardSlot(card) * 3;
        out
          ..fillRange(at, at + 3, 0)
          ..[at + holder] = 1;
      }
    }
    return out;
  }

  /// [holderProbabilities] and, when the net has them, the structure heads.
  (List<List<double>>, BeliefStructure?) predict(
    GameSnapshot snapshot,
    int seat,
  ) {
    final out = _outputs(snapshot, seat);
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
