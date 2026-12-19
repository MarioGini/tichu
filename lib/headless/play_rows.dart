import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/play_transformer.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// Writes the halving search's decisions as play net training rows
/// (`headless --play-rows=PATH`, read by `rl/play/play_train.py`): one JSON line
/// per decision once its round is over, with the columns of the npz rows
/// (s, p, z, pick, and per candidate w, f, q, n).
class PlayRowsWriter {
  final IOSink output;

  /// The decisions of the round in play, with their team (0 = even seats).
  final List<(int, Map<String, Object?>)> _pending = [];

  int rows = 0;

  PlayRowsWriter(this.output);

  /// Records [decision] ([EndgameSearcher.onSearched]).
  void add(SearchedDecision decision) {
    final holders = decision.holders;
    if (holders == null) {
      throw StateError('play rows need belief worlds (the beliefs are p)');
    }
    final snapshot = decision.snapshot;
    final encoder = FeatureEncoder(
      snapshot: snapshot,
      playerId: decision.playerId,
    );
    final s = encodeStateFeatures(
      snapshot: snapshot,
      playerId: decision.playerId,
    );
    final seat = snapshot.players
        .firstWhere((p) => p.id == decision.playerId)
        .seat;
    List<double> features(TichuTurn? turn) {
      final f = Float64List(actionFeatureCount);
      encoder.writeActionFeatures(
        turn ?? TichuTurn(TurnType.none, const <Card>[]),
        f,
        0,
        isPass: turn == null,
      );
      return f;
    }

    final result = decision.result;
    _pending.add((
      seat % 2,
      {
        's': s.sublist(0, valueStateColumns),
        'p': holders,
        'pick': result.pick,
        'w': [
          for (final turn in decision.turns)
            actionTokens(turn?.cards ?? const <Card>[]),
        ],
        'f': [for (final turn in decision.turns) features(turn)],
        'q': result.means,
        'n': result.samples,
      },
    ));
  }

  /// Writes the round's decisions with its call-free difference z from
  /// each decision's team, once [state]'s round is complete.
  void endRound(GameEngineState state) {
    final score = state.scoreTracker.state;
    final last = score.rounds.last;
    final one = score.teamOneRound - last.teamOneBonusPoints;
    final two = score.teamTwoRound - last.teamTwoBonusPoints;
    for (final (team, row) in _pending) {
      output.writeln(
        jsonEncode({...row, 'z': team == 0 ? one - two : two - one}),
      );
      rows++;
    }
    _pending.clear();
  }
}

/// The state feature columns the value and play nets read (TRICK, SEATS
/// and SELF end here; `rl/value/value_inputs.py` SELF.stop).
const int valueStateColumns = 191;
