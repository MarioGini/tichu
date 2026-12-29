// Training rows for the play net from the search (rl/play/search_train.py):
// what every move of a decision is worth against the net's own, over deals
// of the hidden cards.
//
//   dart compile exe lib/headless/search_labels.dart -o build/bin/search_labels
//   build/bin/search_labels --net=PLAY_NET --rate=0.25 < games.jsonl > rows.bin
//
// Replays recorded games and, at a sample of the decisions with a choice,
// plays the net's move and its best other ones (--moves in all, the pass
// always) out in the same --worlds deals from the belief net, cut after
// --leaf actions by the value net, as the shipped search does. Unlike the
// search's halving, no move is dropped after bad luck, so the means are fair
// to every move (rl/FINDINGS.md).
//
// Output: a JSON header line, then per decision, little-endian:
//   int32 x 7: options n, the net's move, match, round, action number in the
//     round's record, seat, moves m so far (`encodeMoves`),
//   int8 x 56: `MoveSequence.playedAt`,
//   int8 x (m x moveFieldCount): the moves, padded to 4 bytes,
//   float32: the state features, every option's action features, and per
//     option its advantage over the net's move in points for the player's
//     team: the mean over the first half of the deals, then over the second
//     (NaN: not played out).
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:tichu/agents/bot_turn_rules.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/move_encoder.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/agents/tichu_ai.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/headless/ai_specs.dart';
import 'package:tichu/headless/native_mlp_kernel.dart';
import 'package:tichu/headless/native_transformer_kernel.dart';
import 'package:tichu/headless/play_options.dart';
import 'package:tichu/headless/recorded_games.dart';

typedef _Row = ({
  int chosen,
  int number,
  int seat,
  MoveSequence moves,
  List<double> floats,
  int options,
});

/// The options to play out: the net's best [limit] by [points], and the
/// pass (the last of [options]) in any case.
List<int> _candidates(List<double> points, PlayOptions options, int limit) {
  final order = [for (var i = 0; i < points.length; i++) i]
    ..sort((a, b) => points[b].compareTo(points[a]));
  final pass = options.turns.length;
  final keep = order.take(limit).toList();
  if (options.canPass && !keep.contains(pass)) keep.last = pass;
  return keep;
}

void _write(
  BytesBuilder out,
  _Row row, {
  required int match,
  required int round,
}) {
  final moves = row.moves.moves;
  final bytes = 7 * 4 + 56 + (moves.length * moveFieldCount + 3) ~/ 4 * 4;
  final data = ByteData(bytes + 4 * row.floats.length);
  var at = 0;
  for (final x in [
    row.options,
    row.chosen,
    match,
    round,
    row.number,
    row.seat,
    moves.length,
  ]) {
    data.setInt32(at, x, Endian.little);
    at += 4;
  }
  for (final x in row.moves.playedAt) {
    data.setInt8(at++, x);
  }
  for (final move in moves) {
    for (final x in move) {
      data.setInt8(at++, x);
    }
  }
  at = bytes;
  for (final x in row.floats) {
    data.setFloat32(at, x, Endian.little);
    at += 4;
  }
  out.add(data.buffer.asUint8List());
}

Future<void> main(List<String> args) async {
  var net = ShippedBots.playPolicyAsset;
  String? kernelPath;
  var bf16 = false;
  var rate = 0.25;
  var seed = 1;
  var worlds = 16;
  var leaf = ShippedBots.valueSearch.leafAfter;
  var limit = ShippedBots.valueSearch.maxActions;
  for (final arg in args) {
    final eq = arg.indexOf('=');
    final value = arg.substring(eq + 1);
    switch (eq < 0 ? arg : arg.substring(0, eq)) {
      case '--net':
        net = value;
      case '--native-kernel':
        kernelPath = value;
      case '--native-bf16':
        bf16 = true;
      case '--rate':
        rate = double.parse(value);
      case '--seed':
        seed = int.parse(value);
      case '--worlds':
        worlds = int.parse(value);
      case '--leaf':
        leaf = value == 'none' ? null : int.parse(value);
      case '--moves':
        limit = int.parse(value);
      default:
        stderr.writeln('Unknown argument: $arg');
        exitCode = 64;
        return;
    }
  }
  if (worlds < 2 || worlds.isOdd || limit < 2) {
    stderr.writeln('--worlds must be even and --moves at least 2');
    exitCode = 64;
    return;
  }
  final random = Random(seed);
  final ai = loadAi(
    'v12:net=$net',
    simd: true,
    playScorer: kernelPath == null
        ? null
        : NativeMlpKernel.open(kernelPath).scorer,
    transformerEncoder: kernelPath == null
        ? null
        : NativeTransformerKernel.open(
            kernelPath,
            precision: bf16
                ? TransformerPrecision.bf16
                : TransformerPrecision.fp32,
          ).encoder,
  ) as BotAi;
  final plain = ai.bot.withEndgameSearch(null);
  final dealerOf = ai.search!.belief!.handDealer!;
  final evaluator = ai.search!.value;
  final agents = [for (var seat = 0; seat < 4; seat++) plain.build(seat)];

  stdout.writeln(
    jsonEncode({
      's': stateFeatureCount,
      'a': actionFeatureCount,
      'q': moveFieldCount,
      'version': 1,
    }),
  );
  var number = 0;
  final counts = await convertRecords<_Row>(
    collect: (rows, record, state, action) async {
      if (state.roundLog.isEmpty && rows.isEmpty) number = 0;
      number++;
      if (action is! PlayTurnAction && action is! PassAction) return;
      final seat = state.currentSeat;
      if (state.seatOf(action.playerId) != seat) return;
      if (random.nextDouble() >= rate) return;
      final snapshot = GameSnapshot.of(state);
      final searchable = searchableActions(snapshot, seat);
      if (searchable == null) return;
      final options = PlayOptions(
        searchable.turns,
        canPass: searchable.canPass,
      );
      if (options.count < 2) return;
      final agent = agents[seat];
      final points = agent.playPolicy.pointValues(
        snapshot,
        options.turns,
        canPass: options.canPass,
      );
      final candidates = _candidates(points, options, limit);
      final dealer = dealerOf(snapshot, seat, UnseenCards.of(state, seat));
      final leads = await EndgameSearcher.rollOutWorlds(
        state,
        [
          for (var w = 0; w < worlds; w++)
            dealUnseen(state, seat, random, dealer: dealer),
        ],
        [
          for (final i in candidates)
            if (i < options.turns.length)
              agent.playActionFor(snapshot, options.turns[i])
            else
              PassAction(playerId: state.players[seat].id),
        ],
        plain.build,
        leafAfter: leaf,
        value: evaluator,
      );
      // The net's move is the first candidate.
      final sign = seat.isEven ? 1 : -1;
      List<double> means(Iterable<List<double>> half) {
        final out = List<double>.filled(options.count, double.nan);
        for (final (k, i) in candidates.indexed) {
          var sum = 0.0;
          for (final row in half) {
            sum += row[k] - row[0];
          }
          out[i] = sign * sum / (worlds / 2);
        }
        return out;
      }

      final encoder = FeatureEncoder(snapshot: snapshot, seat: seat);
      rows.add((
        chosen: candidates.first,
        number: number - 1,
        seat: seat,
        moves: encodeMoves(snapshot, seat),
        options: options.count,
        floats: [
          ...encoder.stateFeatures,
          for (final features in options.features(encoder)) ...features,
          ...means(leads.take(worlds ~/ 2)),
          ...means(leads.skip(worlds ~/ 2)),
        ],
      ));
    },
    write: (out, rows, record, round, end) {
      for (final row in rows) {
        _write(out, row, match: record['episode'] as int, round: round);
      }
    },
  );
  stderr.writeln(
    'rounds=${counts.rounds} skipped=${counts.skipped} '
    'decisions=${counts.rows}',
  );
}
