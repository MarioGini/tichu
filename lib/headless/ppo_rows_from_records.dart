// PPO rows from the game records of sampled self-play (`headless
// --format=records --nn-policy=ACTOR --policy-temperature=T`): replays every
// round in the engine and, for every play decision of the learner seats,
// and every Tichu and Grand Tichu call decision, writes what the actor saw and chose and
// what the critic needs (rl/ppo/ppo_data.py reads them).
//
//   dart compile exe lib/headless/ppo_rows_from_records.dart \
//       -o build/bin/ppo_rows
//   build/bin/ppo_rows --seats=0,1,2,3 < run.games.jsonl > run.bin
//
// With `--ai=NAME`, a record that names its seats' AIs (`ais`, games against
// `headless --opponent-ai`) has as learner seats those NAME plays (`policy`
// for the policy flags); records without `ais` keep `--seats`.
//
// A decision is what BotAgent draws from with the play net
// (`searchableActions`): the wish-filtered legal turns after the
// partner-Tichu guard, then the pass. Forced moves and decisions where the
// player can go out (a hard rule) are not written. A call decision is the
// question BotAgent.selectAction asks before a play while the player
// may still call and the partner has not called: answered yes by
// CallTichuAction, no by the play. It comes before that play's decision.
// A Grand Tichu decision is the answer to the Grand Tichu request (none
// when the partner called Grand Tichu), the seat's first decision. A schupf
// decision is the three cards passed. Rounds
// whose replay does not reach the recorded result are skipped (counted on
// stderr).
//
// Output: one JSON header line {"s": state feature count, "a": action
// feature count, "c": call feature count, "h": round input count,
// "version": 3}, then one packed
// little-endian row per decision, in game order:
//   int32 x 11: kind (0 play, 1 Tichu call, 2 Grand Tichu call, 3 schupf: its
//     chosen index is (left * 56 + partner) * 56 + right, card slots), action
//     count n (2 for a
//     call), chosen index (1 = call), match (episode), round,
//     seat, decision number of the seat in the round, the seat's team's
//     round points, the other team's (both with the call bonuses), and
//     the card-point difference without the call bonuses (the value net's
//     label), number of round inputs that are 1;
//   int8 x 64: how the round ended, relative to the seat (0 self, 1 left,
//     2 partner, 3 right): first out, double victory (0 us, 1 them,
//     2 none), last (-1 after a double victory); who is already out first
//     at the decision (-1 nobody); the calls of self, left, partner,
//     right at the decision (0 none, 1 Tichu, 2 Grand Tichu); then the
//     56 holders per card slot (-1 mine or played, 0 left, 1 partner,
//     2 right);
//   float32, a play: the state features, then n x the action features
//     (the play net's inputs, in the order the actor scored them);
//   float32, a call: the call features (callFeatures, which start with
//     the state features), then the heuristic's margin
//     (DefaultTichuCallStrategy.tichuMargin, grandMargin for Grand; 0 for
//     a schupf);
//   int32: the round inputs that are 1 (roundInputs, a deep play net's).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:tichu/agents/agent_decisions.dart';
import 'package:tichu/agents/bot_turn_rules.dart';
import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/nn/call_features.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/play_trunk.dart';
import 'package:tichu/agents/tichu_call_strategy.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/headless/play_options.dart';
import 'package:tichu/headless/recorded_games.dart';

const int _headerInts = 11;
const int _headerBytes = 4 + 4 + 56;

/// A decision written once its round is over (the outcome fields follow
/// from the round's end).
class _Decision {
  _Decision(
    GameSnapshot snapshot,
    this.seat, {
    required this.kind,
    required this.n,
    required this.chosen,
    required this.features,
  }) : firstOut = snapshot.scoreState.finishOrder.isEmpty
           ? -1
           : (snapshot.scoreState.finishOrder.first - seat) % 4,
       calls = [
         for (var k = 0; k < 4; k++)
           snapshot.scoreState.tichuCalls[(seat + k) % 4].index,
       ],
       holders = holdersAround(snapshot.hands, seat),
       roundOn = roundInputs(snapshot, seat);

  final int seat;
  final int kind;
  final int n;
  final int chosen;
  final int firstOut;
  final List<int> calls;
  final List<int> holders;
  final List<double> features;

  /// The [roundInputs] that are 1.
  final List<int> roundOn;
}

/// Recorded turns the play net has no action for (not written).
var _unrepresented = 0;

/// The play [seat] chose in [snapshot], or null when the agent did not
/// draw it from the play net.
_Decision? _play(GameSnapshot snapshot, int seat, GameAction chosen) {
  if (chosen is! PlayTurnAction && chosen is! PassAction) return null;
  final searchable = searchableActions(snapshot, seat);
  if (searchable == null) return null;
  final options = PlayOptions(searchable.turns, canPass: searchable.canPass);
  if (options.count < 2) return null;
  final index = options.indexOf(chosen);
  if (index < 0) {
    _unrepresented++;
    return null;
  }
  final encoder = FeatureEncoder(snapshot: snapshot, seat: seat);
  return _Decision(
    snapshot,
    seat,
    kind: 0,
    n: options.count,
    chosen: index,
    features: [
      ...encoder.stateFeatures,
      for (final action in options.features(encoder)) ...action,
    ],
  );
}

/// The Tichu call decision before [chosen], or null when BotAgent did not
/// ask it (see the file comment).
_Decision? _tichu(GameSnapshot snapshot, int seat, GameAction chosen) {
  if (chosen is! CallTichuAction && chosen is! PlayTurnAction ||
      !snapshot.canCallTichu(seat) ||
      snapshot.scoreState.tichuCalls[(seat + 2) % 4] != TichuCall.none) {
    return null;
  }
  return _Decision(
    snapshot,
    seat,
    kind: 1,
    n: 2,
    chosen: chosen is CallTichuAction ? 1 : 0,
    features: [
      ...callFeatures(snapshot, seat),
      const DefaultTichuCallStrategy().tichuMargin(snapshot, seat),
    ],
  );
}

/// The Grand Tichu decision [chosen], or null when the player does not
/// decide (the partner called Grand Tichu).
_Decision? _grandTichu(
  GameSnapshot snapshot,
  int seat,
  GrandTichuDecisionAction chosen,
) => DefaultTichuCallStrategy.partnerCalledGrand(snapshot, seat)
    ? null
    : _Decision(
        snapshot,
        seat,
        kind: 2,
        n: 2,
        chosen: chosen.call ? 1 : 0,
        features: [
          ...callFeatures(snapshot, seat),
          const DefaultTichuCallStrategy().grandMargin(snapshot, seat),
        ],
      );

/// The schupf [chosen], as a row like a call's.
_Decision _schupf(GameSnapshot snapshot, int seat, SchupfAction chosen) =>
    _Decision(
      snapshot,
      seat,
      kind: 3,
      n: 1,
      chosen: [
        chosen.toLeft,
        chosen.toPartner,
        chosen.toRight,
      ].fold(0, (all, card) => all * CardKnowledge.slotCount + cardSlot(card)),
      features: [...callFeatures(snapshot, seat), 0],
    );

/// The packed row of [d], the [number]th decision of its seat (see the file
/// comment for the layout).
Uint8List _pack(
  _Decision d, {
  required int number,
  required int match,
  required int round,
  required ScoreState score,
}) {
  final end = outcomeFor(score, d.seat);
  final data = ByteData(
    4 * _headerInts + _headerBytes + 4 * (d.features.length + d.roundOn.length),
  );
  var at = 0;
  for (final x in [
    d.kind,
    d.n,
    d.chosen,
    match,
    round,
    d.seat,
    number,
    end.us,
    end.them,
    end.cardLead,
    d.roundOn.length,
  ]) {
    data.setInt32(at, x, Endian.little);
    at += 4;
  }
  for (final x in [
    end.first,
    end.doubleWin,
    end.last,
    d.firstOut,
    ...d.calls,
    ...d.holders,
  ]) {
    data.setInt8(at++, x);
  }
  for (final x in d.features) {
    data.setFloat32(at, x, Endian.little);
    at += 4;
  }
  for (final x in d.roundOn) {
    data.setInt32(at, x, Endian.little);
    at += 4;
  }
  return data.buffer.asUint8List();
}

Future<void> main(List<String> args) async {
  var seats = {0, 1, 2, 3};
  String? learnerAi;
  for (final arg in args) {
    if (arg.startsWith('--ai=')) {
      learnerAi = arg.substring('--ai='.length);
    } else if (arg.startsWith('--seats=')) {
      seats = {
        for (final s in arg.substring('--seats='.length).split(','))
          int.parse(s),
      };
    } else {
      stderr.writeln('Unknown argument: $arg');
      exitCode = 64;
      return;
    }
  }
  stdout.writeln(
    jsonEncode({
      's': stateFeatureCount,
      'a': actionFeatureCount,
      'c': callFeatureCount,
      'h': roundInputCount,
      'version': 3,
    }),
  );
  final (:rounds, :skipped, :rows) = await convertRecords<_Decision>(
    collect: (rows, record, state, action) {
      final request = AgentDecisions.next(state);
      // The player to move (a bomb out of turn is no decision of theirs).
      if (request == null || state.seatOf(action.playerId) != request.seat) {
        return;
      }
      final seat = request.seat;
      final ais = record['ais'] as List<dynamic>?;
      final learns = learnerAi != null && ais != null
          ? ais[seat] == learnerAi
          : seats.contains(seat);
      if (!learns) return;
      final snapshot = GameSnapshot.of(state);
      rows.addAll(
        switch (request.decision) {
          Decision.grandTichu => [
            _grandTichu(snapshot, seat, action as GrandTichuDecisionAction),
          ],
          Decision.schupf => [
            if (action is SchupfAction) _schupf(snapshot, seat, action),
          ],
          Decision.turn => [
            _tichu(snapshot, seat, action),
            _play(snapshot, seat, action),
          ],
          _ => const <_Decision?>[],
        }.nonNulls,
      );
    },
    write: (out, rows, record, round, end) {
      final numbers = List<int>.filled(4, 0);
      for (final row in rows) {
        out.add(
          _pack(
            row,
            number: numbers[row.seat]++,
            match: record['episode'] as int,
            round: round,
            score: end.score,
          ),
        );
      }
    },
  );
  stderr.writeln(
    'rounds=$rounds skipped=$skipped rows=$rows '
    'unrepresented=$_unrepresented',
  );
}
