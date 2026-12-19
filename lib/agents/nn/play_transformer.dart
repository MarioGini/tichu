import 'dart:math';
import 'dart:typed_data';

import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/nn/safetensors.dart';
import 'package:tichu/agents/nn/value_transformer.dart';
import 'package:tichu/agents/play_selection_strategy.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// Transformer play net (`rl/play/play_transformer.py`, trained and exported by
/// `rl/play/play_train.py`): the value net's rank-token trunk, run on what the
/// player sees (the belief net's card locations for the hidden cards), and
/// a play head that values every legal action in round points with one
/// trunk pass per decision.
class PlayTransformer {
  /// The trunk and its value head (`trunk.` tensors).
  final ValueTransformer trunk;

  /// Card locations of the hidden cards: the belief net the file carries
  /// (`rl/play/play_train.py --belief-net`), the one the net was trained with.
  final BeliefModel belief;

  final _Dense _query;
  final _Dense _cards;
  final _Dense _action;
  final _Dense _out;

  PlayTransformer._(
    this.trunk,
    this.belief,
    this._query,
    this._cards,
    this._action,
    this._out,
  );

  factory PlayTransformer.fromSafetensorsBytes(
    Uint8List bytes, {
    TokenEncoderFactory? encoder,
  }) {
    final file = Safetensors.parse(bytes);
    if (file.meta('kind') != 'play_transformer') {
      throw const FormatException('not a play transformer');
    }
    if (!Mlp.carries(bytes, Mlp.beliefPrefix)) {
      throw const FormatException(
        'play transformer without its belief net (rl/play/play_train.py '
        '--belief-net)',
      );
    }
    final belief = BeliefModel(
      Mlp.fromSafetensorsBytes(bytes, prefix: Mlp.beliefPrefix).$1,
    );
    if (int.parse(file.meta('action_features')) != actionFeatureCount ||
        int.parse(file.meta('action_tokens')) != actionTokenCount) {
      throw const FormatException('play transformer: other action inputs');
    }
    final trunk = ValueTransformer.read(
      file,
      prefix: 'trunk.',
      encoder: encoder,
    );
    final dim = trunk.dim;
    _Dense dense(String name, int outputs, int inputs, {bool bias = true}) =>
        _Dense(
          file.tensor('$name.weight', [outputs, inputs]),
          bias ? file.tensor('$name.bias', [outputs]) : null,
          inputs,
          outputs,
        );
    return PlayTransformer._(
      trunk,
      belief,
      dense('query', dim, dim),
      dense('cards', dim, dim, bias: false),
      dense('action', dim, actionFeatureCount, bias: false),
      dense('out', 1, dim),
    );
  }

  /// The value of each of [plays] for [playerId] in round points (us minus
  /// them, without call bonuses) and, with [canPass], of the pass (last).
  List<double> pointValues(
    GameSnapshot snapshot,
    String playerId,
    List<TichuTurn> plays, {
    required bool canPass,
  }) {
    final encoder = FeatureEncoder(snapshot: snapshot, playerId: playerId);
    Float64List features(TichuTurn play, {required bool isPass}) {
      final f = Float64List(actionFeatureCount);
      encoder.writeActionFeatures(play, f, 0, isPass: isPass);
      return f;
    }

    final pass = TichuTurn(TurnType.none, const <Card>[]);
    return values(
      encodeStateFeatures(snapshot: snapshot, playerId: playerId),
      belief.holderProbabilities(snapshot, playerId),
      [
        for (final play in plays) actionTokens(play.cards),
        if (canPass) actionTokens(const <Card>[]),
      ],
      [
        for (final play in plays) features(play, isPass: false),
        if (canPass) features(pass, isPass: true),
      ],
    );
  }

  /// The values (points) of actions with rank-token cards [w]
  /// ([actionTokens]) and features [f], for state features [s] and
  /// beliefs [holders] (`rl/play/play_train.py` rows: s, p, w, f).
  List<double> values(
    List<double> s,
    List<List<double>> holders,
    List<Float64List> w,
    List<Float64List> f,
  ) {
    final (public, structures, where) = playInputs(trunk, s, holders);
    final y = trunk.tokenStates(public, structures, where, allTokens: true);
    final dim = trunk.dim;
    final query = Float64List(dim);
    _query.apply(y[0], query);
    final pooled = Float64List(dim);
    final hidden = Float64List(dim);
    final out = Float64List(1);
    double value(int a) {
      pooled.fillRange(0, dim, 0);
      for (var t = 0; t < actionTokenCount; t++) {
        final weight = w[a][t];
        if (weight == 0) continue;
        final token = y[_firstRankToken + t];
        for (var d = 0; d < dim; d++) {
          pooled[d] += weight * token[d];
        }
      }
      _cards.apply(pooled, hidden);
      _action.add(f[a], hidden);
      for (var d = 0; d < dim; d++) {
        hidden[d] = max(0, hidden[d] + query[d]);
      }
      _out.apply(hidden, out);
      return out[0] * trunk.scale;
    }

    return [for (var a = 0; a < w.length; a++) value(a)];
  }
}

/// A [PlayTransformer] as a bot's play strategy: the highest-valued action;
/// its values are the prior of the bot's search ([PointValuePolicy]).
class TransformerPlayStrategy
    implements PlaySelectionStrategy, FullTurnPolicy, PointValuePolicy {
  final PlayTransformer net;
  final String playerId;

  TransformerPlayStrategy(this.net, this.playerId);

  @override
  List<double> pointValues(
    GameSnapshot snapshot,
    List<TichuTurn> plays, {
    required bool canPass,
  }) => net.pointValues(snapshot, playerId, plays, canPass: canPass);

  @override
  TichuTurn selectPlay(
    GameSnapshot snapshot,
    List<TichuTurn> plays,
    DeckState deck,
    List<Card> hand,
  ) => plays[_best(pointValues(snapshot, plays, canPass: false))];

  @override
  TichuTurn? selectTurnOrPass(
    GameSnapshot snapshot,
    List<TichuTurn> legalTurns,
    DeckState deck,
    List<Card> hand, {
    required bool canPass,
  }) {
    final best = _best(pointValues(snapshot, legalTurns, canPass: canPass));
    return best == legalTurns.length ? null : legalTurns[best];
  }

  static int _best(List<double> values) {
    var best = 0;
    for (var i = 1; i < values.length; i++) {
      if (values[i] > values[best]) best = i;
    }
    return best;
  }
}

/// Rank tokens an action's cards fall on: 13 ranks, then the specials.
const int actionTokenCount = 14;

/// The trunk's first rank token (after the public and 4 seat tokens).
const int _firstRankToken = 5;

/// The cards of an action per rank token, / 4 (`rl/play/play_train.py` row
/// column `w`).
Float64List actionTokens(List<Card> cards) {
  final w = Float64List(actionTokenCount);
  for (final card in cards) {
    final slot = cardSlot(card);
    w[slot >= CardKnowledge.mahJongSlot ? actionTokenCount - 1 : slot % 13] +=
        0.25;
  }
  return w;
}

/// The trunk inputs of the player's view from their state features [s]
/// (`rl/play/play_transformer.py` `play_tokens`): the public inputs, the seats' structure (the player's
/// hand; 0 for the hidden hands) and each card slot's location
/// distribution, the hidden cards' from [holders] (`p[slot][k]`, k = left,
/// partner, right).
(List<double>, List<List<double>>, Float64List) playInputs(
  ValueTransformer trunk,
  List<double> s,
  List<List<double>> holders,
) {
  final where = Float64List(_slots * _locations);
  final hands = [for (var k = 0; k < 4; k++) Float64List(_slots)];
  for (var c = 0; c < _slots; c++) {
    final mine = s[handOffset + c];
    final played = s[playedOffset + c];
    final hidden = mine + played >= 1 ? 0.0 : 1 - mine - played;
    where[c * _locations] = mine;
    hands[0][c] = mine;
    for (var k = 0; k < 3; k++) {
      final p = holders[c][k] * hidden;
      where[c * _locations + 1 + k] = p;
      hands[1 + k][c] = p;
    }
    where[c * _locations + _locations - 1] = played;
  }
  final structures = [
    handStructure(hands[0]),
    for (var k = 0; k < 3; k++) List<double>.filled(handStructureCount, 0),
  ];
  return (trunk.publicInputs(s, hands), structures, where);
}

const int _slots = 56;
const int _locations = 5;

/// A dense layer, `out = W x (+ b)`; [add] accumulates into `out`.
class _Dense {
  final Float64List weight;
  final Float64List? bias;
  final int inputs;
  final int outputs;

  _Dense(this.weight, this.bias, this.inputs, this.outputs);

  void apply(List<double> x, Float64List out) {
    final b = bias;
    for (var o = 0; o < outputs; o++) {
      out[o] = b == null ? 0 : b[o];
    }
    add(x, out);
  }

  void add(List<double> x, Float64List out) {
    for (var o = 0; o < outputs; o++) {
      var sum = 0.0;
      final row = o * inputs;
      for (var i = 0; i < inputs; i++) {
        sum += weight[row + i] * x[i];
      }
      out[o] += sum;
    }
  }
}
