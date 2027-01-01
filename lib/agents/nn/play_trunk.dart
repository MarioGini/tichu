import 'dart:math';
import 'dart:typed_data';

import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/nn/call_features.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/linear.dart';
import 'package:tichu/agents/nn/safetensors.dart';
import 'package:tichu/agents/nn/value_transformer.dart';
import 'package:tichu/game/game_snapshot.dart';

/// The moves (plays and passes) a deep play net reads in order, the latest
/// first; what older ones showed is in the state features.
const int recentMoveLimit = 20;

/// Inputs per move, one-hot: who moved (0 the player, 1 left, 2 partner,
/// 3 right), whether the move led a trick, whether it was a pass, and of a
/// play its type, value (rounded down, at most 26) and number of cards.
const int recentMoveWidth = 4 + 1 + 1 + _types + _values + _lengths;
const int _types = 10;
const int _values = 27;
const int _lengths = 15;

/// Inputs of a deep play net after the state features, all 0 or 1: the
/// recent moves, the cards received at the schupf ([receivedSchupfCards]),
/// and the cards passed to left, partner and right.
const int roundInputCount =
    recentMoveLimit * recentMoveWidth + 2 * receivedFeatureCount;

/// Inputs of a [PlayTrunk].
const int trunkInputCount = stateFeatureCount + roundInputCount;

/// Which of the [roundInputCount] inputs are 1 for [seat] in [snapshot].
List<int> roundInputs(GameSnapshot snapshot, int seat) {
  final on = <int>[];
  final log = snapshot.roundLog;
  for (var ago = 0; ago < min(recentMoveLimit, log.length); ago++) {
    final move = log[log.length - 1 - ago];
    final at = ago * recentMoveWidth;
    on.add(at + (move.seat - seat) % 4);
    if (move.trickWinner == null) on.add(at + 4);
    if (move.isPass) {
      on.add(at + 5);
      continue;
    }
    final turn = move.turn;
    on
      ..add(at + 6 + turn.type.index)
      ..add(at + 6 + _types + turn.value.floor().clamp(0, _values - 1))
      ..add(at + 6 + _types + _values + turn.length);
  }
  const received = recentMoveLimit * recentMoveWidth;
  for (final (block, card) in receivedSchupfCards(snapshot, seat)) {
    if (card != null) {
      on.add(received + block * CardKnowledge.slotCount + cardSlot(card));
    }
  }
  final pass = snapshot.schupf[seat];
  if (pass != null) {
    for (final (k, card) in pass.cards.indexed) {
      on.add(
        received +
            receivedFeatureCount +
            k * CardKnowledge.slotCount +
            cardSlot(card),
      );
    }
  }
  return on;
}

/// The state part of a deep play net (`rl/ppo/deep_net.py`): a residual net
/// that runs once per decision; a small net then scores every action from
/// its output ([TrunkRunner.run]) and the action's features.
///
/// `h = input(x)`, per block `h += b(relu(a(norm(h))))`, last a norm.
class PlayTrunk {
  PlayTrunk._(this.dim, this.hidden, this.blocks, this._file);

  /// The trunk in the play net [file] of this [kind].
  factory PlayTrunk.read(Safetensors file) {
    final inputs = int.parse(file.meta('builder.inputs'));
    if (inputs != trunkInputCount) {
      throw FormatException(
        'deep play net of $inputs inputs, not $trunkInputCount',
      );
    }
    return PlayTrunk._(
      int.parse(file.meta('builder.dim')),
      int.parse(file.meta('builder.hidden')),
      int.parse(file.meta('builder.blocks')),
      file,
    );
  }

  /// The metadata that marks a play net file with a trunk.
  static const kindKey = 'builder.kind';
  static const kind = 'deep_play';

  /// The prefix of a plain play net in the same file, whose scores are added
  /// to the deep net's (`DeepPlayNet.base`).
  static const basePrefix = 'base.';

  final int dim;
  final int hidden;
  final int blocks;
  final Safetensors _file;

  /// Weights (row-major, outputs x inputs) and bias of the input layer.
  Float64List get inputWeight =>
      _file.tensor('trunk.input.weight', [dim, trunkInputCount]);
  Float64List get inputBias => _file.tensor('trunk.input.bias', [dim]);

  /// The scale and bias of the norm before block [b]; [blocks]: the last.
  (Float64List, Float64List) norm(int b) => (
    _file.tensor('trunk.norms.$b.weight', [dim]),
    _file.tensor('trunk.norms.$b.bias', [dim]),
  );

  /// Weights and bias of block [b]'s first ([up]) or second layer.
  (Float64List, Float64List) layer(int b, {required bool up}) {
    final name = 'trunk.${up ? 'ups' : 'downs'}.$b';
    final (outputs, inputs) = up ? (hidden, dim) : (dim, hidden);
    return (
      _file.tensor('$name.weight', [outputs, inputs]),
      _file.tensor('$name.bias', [outputs]),
    );
  }
}

/// Runs a [PlayTrunk].
abstract interface class TrunkRunner {
  /// The trunk's [PlayTrunk.dim] outputs for [inputs] ([trunkInputCount]
  /// values); valid until the next call.
  Float64List run(Float64List inputs);
}

/// Builds the [TrunkRunner] of a trunk (the headless runner: the native
/// kernel).
typedef TrunkRunnerFactory = TrunkRunner Function(PlayTrunk trunk);

/// [TrunkRunner] in Dart.
class DartTrunkRunner implements TrunkRunner {
  DartTrunkRunner._(PlayTrunk trunk, {bool simd = simdByDefault})
    : _input = SparseLinear(
        trunk.inputWeight,
        trunk.inputBias,
        trunkInputCount,
        simd: simd,
      ),
      _norms = [
        for (var b = 0; b <= trunk.blocks; b++)
          LayerNorm(trunk.norm(b).$1, trunk.norm(b).$2),
      ],
      _ups = [
        for (var b = 0; b < trunk.blocks; b++)
          Linear(
            trunk.layer(b, up: true).$1,
            trunk.layer(b, up: true).$2,
            trunk.dim,
            simd: simd,
          ),
      ],
      _downs = [
        for (var b = 0; b < trunk.blocks; b++)
          Linear(
            trunk.layer(b, up: false).$1,
            trunk.layer(b, up: false).$2,
            trunk.hidden,
            simd: simd,
          ),
      ],
      _h = Float64List(trunk.dim),
      _normed = Float64List(trunk.dim),
      _wide = Float64List(trunk.hidden),
      _step = Float64List(trunk.dim);

  /// One runner per trunk: searches build new bots for every decision.
  static final Expando<DartTrunkRunner> _runners = Expando();

  static TrunkRunner of(PlayTrunk trunk) =>
      _runners[trunk] ??= DartTrunkRunner._(trunk);

  final SparseLinear _input;
  final List<LayerNorm> _norms;
  final List<Linear> _ups;
  final List<Linear> _downs;
  final Float64List _h;
  final Float64List _normed;
  final Float64List _wide;
  final Float64List _step;

  @override
  Float64List run(Float64List inputs) {
    _input.apply(inputs, _h);
    for (var b = 0; b < _ups.length; b++) {
      _norms[b].apply(_h, _normed);
      _ups[b].apply(_normed, _wide);
      for (var i = 0; i < _wide.length; i++) {
        if (_wide[i] < 0) _wide[i] = 0;
      }
      _downs[b].apply(_wide, _step);
      for (var i = 0; i < _h.length; i++) {
        _h[i] += _step[i];
      }
    }
    _norms.last.apply(_h, _normed);
    return _normed;
  }
}
