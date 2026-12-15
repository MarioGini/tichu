// Replays the game records of a headless bc-jsonl file (`--record-games`)
// and checks that they are complete: every round is replayed in the
// engine from its recorded deal and actions, the state features of every
// play row (found by its `round` / `step`) are recomputed and compared with
// the logged ones, and the round results must match.
//
//   dart compile exe lib/headless/replay_game_records.dart -o build/bin/replay_records
//   build/bin/replay_records rollout.jsonl
//
// The same replay is how any future feature can be computed for old data.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';
import 'package:tichu/headless/recorded_games.dart';

Future<void> main(List<String> args) async {
  final byEpisode = <int, List<Map<String, dynamic>>>{};
  for (final line in File(args.single).readAsLinesSync()) {
    if (!line.contains('"game_record"') && !line.contains('"step"')) continue;
    final row = jsonDecode(line) as Map<String, dynamic>;
    (byEpisode[row['episode'] as int] ??= []).add(row);
  }
  var rounds = 0;
  var roundsOk = 0;
  var rows = 0;
  var rowsOk = 0;
  for (final MapEntry(key: episode, value: list) in byEpisode.entries) {
    final records = [
      for (final r in list)
        if (r['game_record'] == true) r,
    ];
    final plays = <String, Map<String, dynamic>>{
      for (final r in list)
        if (r['step'] != null) '${r['round']}:${r['step']}': r,
    };
    final engine = GameEngineImpl(random: Random(0));
    final state = engine.createGame(
      gameId: 'replay_$episode',
      players: headlessPlayers,
    );
    engine.startGame(state);
    for (var i = 0; i < records.length; i++) {
      final rec = records[i];
      dealRecordedRound(engine, state, rec, i);
      final actions = rec['actions'] as List<dynamic>;
      for (var k = 0; k < actions.length; k++) {
        AgentDecisions.next(engine, state);
        final row = plays['${rec['round']}:$k'];
        if (row != null) {
          rows++;
          final action = decodeRecordedAction(actions[k] as List<dynamic>);
          final got = encodeStateFeatures(
            snapshot: engine.buildSnapshot(state),
            playerId: action.playerId,
          );
          final want = (row['state_features'] as List<dynamic>).cast<num>();
          var same = got.length == want.length;
          for (var j = 0; same && j < got.length; j++) {
            if ((got[j] - want[j]).abs() > 1e-6) same = false;
          }
          if (same) rowsOk++;
        }
        engine.applyAction(
          state,
          decodeRecordedAction(actions[k] as List<dynamic>),
        );
      }
      rounds++;
      final s = state.scoreTracker.state;
      final result = rec['result'] as List<dynamic>;
      if (s.roundComplete &&
          s.teamOneRound == result[0] &&
          s.teamTwoRound == result[1]) {
        roundsOk++;
      }
    }
  }
  stdout.writeln(
    'rounds replayed: $roundsOk / $rounds with the recorded result; '
    'play rows: $rowsOk / $rows with identical state features',
  );
  if (roundsOk != rounds || rowsOk != rows) exitCode = 1;
}
