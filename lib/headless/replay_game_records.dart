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
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_snapshot.dart';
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
  for (final list in byEpisode.values) {
    final plays = {
      for (final r in list)
        if (r['step'] != null) (r['round'], r['step']): r,
    };
    final engine = GameEngine(random: Random(0));
    final state = engine.createGame(gameId: 'r', players: headlessPlayers);
    final records = list.where((r) => r['game_record'] == true);
    for (final (i, record) in records.indexed) {
      dealRecordedRound(engine, state, record, i);
      for (final (step, entry) in (record['actions'] as List).indexed) {
        final action = decodeRecordedAction(entry as List<dynamic>);
        if (plays[(record['round'], step)] case final row?) {
          rows++;
          final got = encodeStateFeatures(
            snapshot: GameSnapshot.of(state),
            seat: state.seatOf(action.playerId),
          );
          final want = (row['state_features'] as List<dynamic>).cast<num>();
          var same = got.length == want.length;
          for (var j = 0; same && j < got.length; j++) {
            same = (got[j] - want[j]).abs() <= 1e-6;
          }
          if (same) rowsOk++;
        }
        engine.applyAction(state, action);
      }
      rounds++;
      if (endedAsRecorded(state, record)) roundsOk++;
    }
  }
  stdout.writeln(
    'rounds replayed: $roundsOk / $rounds with the recorded result; '
    'play rows: $rowsOk / $rows with identical state features',
  );
  if (roundsOk != rounds || rowsOk != rows) exitCode = 1;
}
