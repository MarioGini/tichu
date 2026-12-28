// Behaviour-cloning rows from recorded games (`--format=records`, the
// `*.games.jsonl.xz` files in Supabase Storage): replays every round in the
// engine from its deal and actions and, for a sample of the play-phase
// turns of the seats whose AI spec starts with --ai, writes the player's
// state features, the features of every legal action (the play net's
// inputs, in its order) and which one the player chose
// (rl/play/clone_train.py reads them).
//
//   dart compile exe lib/headless/clone_rows_from_records.dart \
//       -o build/bin/clone_rows
//   xzcat run.games.jsonl.xz | build/bin/clone_rows --ai=tichubot --rate=0.1
//
// Turns with a single legal action teach nothing and are not written, nor
// are moves the play net has no action for (counted on stderr).
// Rounds whose replay does not reach the recorded result are skipped, and
// so is the rest of a match after a recorded move the current rules reject;
// both are counted on stderr.
//
// Output: one JSON header line, {"s": state feature count, "a": action
// feature count}, then one packed little-endian binary row per turn:
// int32 action count n, int32 chosen index, int32 match (episode) number,
// then float32 state features and n × float32 action features.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:tichu/agents/agent_decisions.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/headless/play_options.dart';
import 'package:tichu/headless/recorded_games.dart';

/// Recorded turns the play net has no action for (not written).
var _unrepresented = 0;

/// One packed row ([main] describes the layout).
Uint8List? _row(GameSnapshot snapshot, int seat, GameAction chosen, int match) {
  final options = PlayOptions.legal(snapshot, seat);
  if (options.count < 2) return null;
  final index = options.indexOf(chosen);
  if (index < 0) {
    _unrepresented++;
    return null;
  }
  final encoder = FeatureEncoder(snapshot: snapshot, seat: seat);
  final s = encoder.stateFeatures;
  final actions = options.features(encoder);
  final data = ByteData(
    12 + 4 * (s.length + actions.length * actionFeatureCount),
  );
  data
    ..setInt32(0, actions.length, Endian.little)
    ..setInt32(4, index, Endian.little)
    ..setInt32(8, match, Endian.little);
  var at = 12;
  for (final x in [...s, for (final a in actions) ...a]) {
    data.setFloat32(at, x, Endian.little);
    at += 4;
  }
  return data.buffer.asUint8List();
}

Future<void> main(List<String> args) async {
  var rate = 0.1;
  var seed = 1;
  String? ai;
  for (final arg in args) {
    if (arg.startsWith('--rate=')) {
      rate = double.parse(arg.substring('--rate='.length));
    } else if (arg.startsWith('--seed=')) {
      seed = int.parse(arg.substring('--seed='.length));
    } else if (arg.startsWith('--ai=')) {
      ai = arg.substring('--ai='.length);
    } else {
      stderr.writeln('Unknown argument: $arg');
      exitCode = 64;
      return;
    }
  }
  if (ai == null) {
    stderr.writeln('--ai=SPEC is required (the AI whose turns to write)');
    exitCode = 64;
    return;
  }
  final player = ai;
  final random = Random(seed);
  stdout.writeln(jsonEncode({'s': stateFeatureCount, 'a': actionFeatureCount}));
  final (:rounds, :skipped, :rows) = await convertRecords<Uint8List>(
    collect: (rows, record, state, action) {
      final request = AgentDecisions.next(state);
      final ais = record['ais'] as List<dynamic>;
      // The player to move (a bomb out of turn is no decision of theirs).
      if (request?.decision == Decision.turn &&
          state.seatOf(action.playerId) == request!.seat &&
          (action is PlayTurnAction || action is PassAction) &&
          (ais[request.seat] as String).startsWith(player) &&
          random.nextDouble() < rate) {
        final row = _row(
          GameSnapshot.of(state),
          request.seat,
          action,
          record['episode'] as int,
        );
        if (row != null) rows.add(row);
      }
    },
    write: (out, rows, _, _, _) => rows.forEach(out.add),
  );
  stderr.writeln(
    'rounds=$rounds skipped=$skipped rows=$rows '
    'unrepresented=$_unrepresented',
  );
}
