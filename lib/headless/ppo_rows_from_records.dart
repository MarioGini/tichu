// PPO rows from the game records of sampled self-play (`headless
// --format=records --nn-policy=ACTOR --policy-temperature=T`): replays every
// round in the engine and, for every play decision of the learner seats,
// every Tichu and Grand Tichu call decision and every pass, writes what the actor saw and chose and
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
// A decision is what SmartAiAgent draws from with the play net
// (`searchableActions`): the wish-filtered legal turns after the
// partner-Tichu guard, then the pass. Forced moves and decisions where the
// player can go out (a hard rule) are not written. A call decision is the
// question SmartAiAgent.selectAction asks before a play while the player
// may still call and the partner has not called: answered yes by
// CallTichuAction, no by the play. It comes before that play's decision.
// A Grand Tichu decision is the answer to the Grand Tichu request (none
// when the partner called Grand Tichu), the seat's first decision. Rounds
// whose replay does not reach the recorded result are skipped (counted on
// stderr).
//
// Output: one JSON header line {"s": state feature count, "a": action
// feature count, "c": call feature count, "version": 3}, then one packed
// little-endian row per decision, in game order:
//   int32 x 10: kind (0 play, 1 Tichu call, 2 Grand Tichu call, 3 pass of
//     cards at the schupf), action
//     count n (2 for a
//     call), chosen index (1 = call), match (episode), round,
//     seat, decision number of the seat in the round, the seat's team's
//     round points, the other team's (both with the call bonuses), and
//     the card-point difference without the call bonuses (the value net's
//     label);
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
//     (DefaultTichuCallStrategy.tichuMargin, grandMargin for Grand);
//   float32, a pass: the state features, the 14 card slots of the hand, the
//     8 context features, the index of the rule's pass, then n x the slots
//     to left, partner, right (SchupfOptions).
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/nn_tichu_call_strategy.dart';
import 'package:tichu/agents/nn/schupf_actor.dart';
import 'package:tichu/agents/rule_schupf_strategy.dart';
import 'package:tichu/agents/smart_ai_agent.dart';
import 'package:tichu/agents/tichu_call_strategy.dart';
import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_exceptions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/headless/recorded_games.dart';

const int _headerInts = 10;
const int _headerBytes = 4 + 4 + 56;

int _seatOf(String id) => headlessPlayers.firstWhere((p) => p.id == id).seat;

String _idAt(int seat) => headlessPlayers[seat % 4].id;

/// A decision written once its round is over (the outcome fields follow
/// from the round's end).
class _Pending {
  final int kind;
  final int n;
  final int chosen;
  final int seat;
  final int number;
  final int firstOut;
  final List<int> calls;
  final List<int> holders;
  final List<double> features;

  _Pending({
    required this.kind,
    required this.n,
    required this.chosen,
    required this.seat,
    required this.number,
    required this.firstOut,
    required this.calls,
    required this.holders,
    required this.features,
  });
}

/// Recorded turns the play net has no action for (not written).
var _unrepresented = 0;

/// The decision of [chosen] in [snapshot], or null when the agent did not
/// draw it from the play net.
_Pending? _decision(GameSnapshot snapshot, GameAction chosen, int number) {
  final id = chosen.playerId;
  final options = SmartAiAgent(id).searchableActions(snapshot);
  if (options == null) return null;
  final (:turns, :canPass) = options;
  final n = turns.length + (canPass ? 1 : 0);
  if (n < 2) return null;
  if (chosen is! PlayTurnAction && chosen is! PassAction) return null;
  final index = switch (chosen) {
    PassAction() => canPass ? turns.length : -1,
    PlayTurnAction(:final cards) => turnIndexOf(turns, cards),
    _ => -1,
  };
  if (index < 0) {
    _unrepresented++;
    return null;
  }
  final encoder = FeatureEncoder(snapshot: snapshot, playerId: id);
  return _pending(
    snapshot,
    id,
    kind: 0,
    n: n,
    chosen: index,
    number: number,
    features: [
      ...encodeStateFeatures(snapshot: snapshot, playerId: id),
      for (final t in turns) ...encoder.actionFeatures(t),
      if (canPass)
        ...encoder.actionFeatures(
          TichuTurn(TurnType.none, const <Card>[]),
          isPass: true,
        ),
    ],
  );
}

/// The Tichu call decision of [chosen]'s player in [snapshot], or null
/// when SmartAiAgent did not ask it (see the file comment).
_Pending? _callDecision(GameSnapshot snapshot, GameAction chosen, int number) {
  final id = chosen.playerId;
  if (chosen is! CallTichuAction && chosen is! PlayTurnAction) return null;
  if (!SmartAiAgent(id).canStillCallTichu(snapshot)) return null;
  final partner = _idAt(_seatOf(id) + 2);
  if ((snapshot.scoreState.tichuCalls[partner] ?? TichuCall.none) !=
      TichuCall.none) {
    return null;
  }
  return _pending(
    snapshot,
    id,
    kind: 1,
    n: 2,
    chosen: chosen is CallTichuAction ? 1 : 0,
    number: number,
    features: [
      ...callFeatures(snapshot, id),
      const DefaultTichuCallStrategy().tichuMargin(snapshot, id),
    ],
  );
}

/// The Grand Tichu decision of [chosen]'s player in [snapshot], or null
/// when the player does not decide (the partner called Grand Tichu).
_Pending? _grandDecision(GameSnapshot snapshot, GameAction chosen, int number) {
  final id = chosen.playerId;
  if (DefaultTichuCallStrategy.partnerCalledGrand(snapshot, id)) return null;
  final called = switch (chosen) {
    GrandTichuDecisionAction(:final call) => call,
    CallGrandTichuAction() => true,
    _ => throw StateError('A Grand Tichu request answered with $chosen'),
  };
  return _pending(
    snapshot,
    id,
    kind: 2,
    n: 2,
    chosen: called ? 1 : 0,
    number: number,
    features: [
      ...callFeatures(snapshot, id),
      const DefaultTichuCallStrategy().grandMargin(snapshot, id),
    ],
  );
}

/// The pass of [chosen] in [snapshot] among [SchupfOptions].
Future<_Pending?> _passDecision(
  GameSnapshot snapshot,
  SchupfAction chosen,
  int number,
) async {
  final id = chosen.playerId;
  final options = await SchupfOptions.of(
    snapshot,
    id,
    const RuleSchupfStrategy(),
  );
  final index = options.indexOf(chosen);
  if (index < 0) {
    _unrepresented++;
    return null;
  }
  final slots = [for (final c in options.hand) cardSlot(c).toDouble()];
  return _pending(
    snapshot,
    id,
    kind: 3,
    n: options.passes.length,
    chosen: index,
    number: number,
    features: [
      ...encodeStateFeatures(snapshot: snapshot, playerId: id),
      ...slots,
      ...options.context,
      options.rule.toDouble(),
      for (final (l, p, r) in options.passes) ...[slots[l], slots[p], slots[r]],
    ],
  );
}

/// A decision of [id] in [snapshot] with what the critic reads there.
_Pending _pending(
  GameSnapshot snapshot,
  String id, {
  required int kind,
  required int n,
  required int chosen,
  required int number,
  required List<double> features,
}) {
  final seat = _seatOf(id);
  final holders = List<int>.filled(CardKnowledge.slotCount, -1);
  for (var k = 0; k < 3; k++) {
    for (final card in snapshot.hands[_idAt(seat + 1 + k)] ?? const <Card>[]) {
      holders[cardSlot(card)] = k;
    }
  }
  final out = snapshot.scoreState.finishOrder;
  return _Pending(
    kind: kind,
    n: n,
    chosen: chosen,
    seat: seat,
    number: number,
    firstOut: out.isEmpty ? -1 : (_seatOf(out.first) - seat) % 4,
    calls: [
      for (var k = 0; k < 4; k++)
        (snapshot.scoreState.tichuCalls[_idAt(seat + k)] ?? TichuCall.none)
            .index,
    ],
    holders: holders,
    features: features,
  );
}

/// The packed row of [d] (see the file comment for the layout).
Uint8List _pack(
  _Pending d, {
  required int match,
  required int round,
  required ScoreState score,
  required List<int> order,
}) {
  final team = d.seat % 2;
  final last = score.rounds.last;
  final cardOne = score.teamOneRound - last.teamOneBonusPoints;
  final cardTwo = score.teamTwoRound - last.teamTwoBonusPoints;
  final doubleWin = order[0] % 2 == order[1] % 2
      ? (order[0] % 2 == team ? 0 : 1)
      : 2;
  final lastOut = doubleWin != 2
      ? -1
      : ([0, 1, 2, 3].firstWhere((x) => !order.take(3).contains(x)) - d.seat) %
            4;
  final data = ByteData(4 * _headerInts + _headerBytes + 4 * d.features.length);
  final ints = [
    d.kind,
    d.n,
    d.chosen,
    match,
    round,
    d.seat,
    d.number,
    if (team == 0) score.teamOneRound else score.teamTwoRound,
    if (team == 0) score.teamTwoRound else score.teamOneRound,
    if (team == 0) cardOne - cardTwo else cardTwo - cardOne,
  ];
  var at = 0;
  for (final x in ints) {
    data.setInt32(at, x, Endian.little);
    at += 4;
  }
  final bytes = [
    (order[0] - d.seat) % 4,
    doubleWin,
    lastOut,
    d.firstOut,
    ...d.calls,
    ...d.holders,
  ];
  for (final x in bytes) {
    data.setInt8(at++, x);
  }
  for (final x in d.features) {
    data.setFloat32(at, x, Endian.little);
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
  final byEpisode = <int, List<Map<String, dynamic>>>{};
  await for (final line
      in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    if (!line.contains('"game_record"')) continue;
    final row = jsonDecode(line) as Map<String, dynamic>;
    (byEpisode[row['episode'] as int] ??= []).add(row);
  }
  stdout.writeln(
    jsonEncode({
      's': stateFeatureCount,
      'a': actionFeatureCount,
      'c': callFeatureCount,
      'version': 3,
    }),
  );
  final out = BytesBuilder(copy: false);
  var rounds = 0;
  var skipped = 0;
  var written = 0;
  for (final MapEntry(key: episode, value: records) in byEpisode.entries) {
    records.sort((a, b) => (a['round'] as int).compareTo(b['round'] as int));
    final engine = GameEngineImpl(random: Random(0));
    final state = engine.createGame(
      gameId: 'ppo_$episode',
      players: headlessPlayers,
    );
    engine.startGame(state);
    for (var i = 0; i < records.length; i++) {
      final rec = records[i];
      dealRecordedRound(engine, state, rec, i);
      final ais = rec['ais'] as List<dynamic>?;
      final learners = learnerAi != null && ais != null
          ? {
              for (var s = 0; s < ais.length; s++)
                if (ais[s] == learnerAi) s,
            }
          : seats;
      final pending = <_Pending>[];
      final numbers = List<int>.filled(4, 0);
      var illegal = false;
      for (final a in rec['actions'] as List<dynamic>) {
        final action = decodeRecordedAction(a as List<dynamic>);
        final request = AgentDecisions.next(engine, state);
        if (request is GrandTichuRequest &&
            action.playerId == request.playerId &&
            learners.contains(_seatOf(action.playerId))) {
          final seat = _seatOf(action.playerId);
          final d = _grandDecision(
            engine.buildSnapshot(state),
            action,
            numbers[seat],
          );
          if (d != null) {
            pending.add(d);
            numbers[seat]++;
          }
        }
        if (action is SchupfAction &&
            learners.contains(_seatOf(action.playerId))) {
          final seat = _seatOf(action.playerId);
          final d = await _passDecision(
            engine.buildSnapshot(state),
            action,
            numbers[seat],
          );
          if (d != null) {
            pending.add(d);
            numbers[seat]++;
          }
        }
        // The player to move (a bomb out of turn is no decision of theirs).
        if (request is TurnRequest &&
            action.playerId == request.playerId &&
            learners.contains(_seatOf(action.playerId))) {
          final seat = _seatOf(action.playerId);
          final snapshot = engine.buildSnapshot(state);
          for (final decide in [_callDecision, _decision]) {
            final d = decide(snapshot, action, numbers[seat]);
            if (d != null) {
              pending.add(d);
              numbers[seat]++;
            }
          }
        }
        try {
          engine.applyAction(state, action);
        } on IllegalActionException {
          illegal = true;
          break;
        }
      }
      rounds++;
      if (illegal) {
        skipped++;
        break;
      }
      final score = state.scoreTracker.state;
      final result = rec['result'] as List<dynamic>;
      if (!score.roundComplete ||
          score.teamOneRound != result[0] ||
          score.teamTwoRound != result[1]) {
        skipped++;
        continue;
      }
      final order = [for (final id in score.finishOrder) _seatOf(id)];
      for (final d in pending) {
        out.add(_pack(d, match: episode, round: i, score: score, order: order));
      }
      written += pending.length;
      if (out.length >= 1 << 20) stdout.add(out.takeBytes());
    }
  }
  stdout.add(out.takeBytes());
  await stdout.flush();
  stderr.writeln(
    'rounds=$rounds skipped=$skipped rows=$written '
    'unrepresented=$_unrepresented',
  );
}
