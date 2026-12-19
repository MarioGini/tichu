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

import 'package:tichu/agents/legal_play_guard.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_exceptions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/move_generator.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/headless/recorded_games.dart';

/// Order-independent identity of a card set (the Phoenix by its slot, so
/// its assigned value does not matter).
String _cardKey(List<Card> cards) =>
    ([for (final c in cards) cardSlot(c)]..sort()).join(',');

/// What the play net tells apart: the move generator offers one
/// representative per combination (type, length, rank, Phoenix or not),
/// whatever its suits.
String _classKey(TichuTurn turn) =>
    '${turn.type.name}|${turn.cards.length}|${turn.value}|'
    '${turn.cards.any((c) => c.face == CardFace.phoenix)}';

/// The legal turn that plays [cards]: the same cards, else their class.
int _indexOf(List<TichuTurn> turns, List<Card> cards) {
  final exact = _cardKey(cards);
  final i = turns.indexWhere((t) => _cardKey(t.cards) == exact);
  if (i >= 0) return i;
  final cls = _classKey(getTurn(cards));
  return turns.indexWhere((t) => _classKey(t) == cls);
}

/// Recorded turns the play net has no action for (not written).
var _unrepresented = 0;

/// One packed row ([main] describes the layout).
Uint8List? _row(GameSnapshot snapshot, GameAction chosen, int match) {
  final id = chosen.playerId;
  final hand = List<Card>.from(snapshot.hands[id] ?? const <Card>[]);
  final turns = LegalPlayGuard.filterMoveGeneratorTurns(
    deck: snapshot.deck,
    hand: hand,
    moveGeneratorTurns: generateLegalTurns(snapshot.deck, hand),
  );
  final canPass = LegalPlayGuard.canPass(deck: snapshot.deck, hand: hand);
  final n = turns.length + (canPass ? 1 : 0);
  if (n < 2) return null;
  final index = switch (chosen) {
    PassAction() => canPass ? turns.length : -1,
    PlayTurnAction(:final cards) => _indexOf(turns, cards),
    _ => -1,
  };
  if (index < 0) {
    // A move the play net cannot choose: the move generator offers only the
    // longest straight-flush bomb, not its shorter parts.
    _unrepresented++;
    return null;
  }
  final encoder = FeatureEncoder(snapshot: snapshot, playerId: id);
  final s = encodeStateFeatures(snapshot: snapshot, playerId: id);
  final actions = [
    for (final t in turns) encoder.actionFeatures(t),
    if (canPass)
      encoder.actionFeatures(
        TichuTurn(TurnType.none, const <Card>[]),
        isPass: true,
      ),
  ];
  final data = ByteData(12 + 4 * (s.length + n * actions.first.length));
  data
    ..setInt32(0, n, Endian.little)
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
  final random = Random(seed);
  final byEpisode = <int, List<Map<String, dynamic>>>{};
  await for (final line
      in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    if (!line.contains('"game_record"')) continue;
    final row = jsonDecode(line) as Map<String, dynamic>;
    (byEpisode[row['episode'] as int] ??= []).add(row);
  }
  stdout.writeln(jsonEncode({'s': stateFeatureCount, 'a': actionFeatureCount}));
  final out = BytesBuilder(copy: false);
  var rounds = 0;
  var skipped = 0;
  var written = 0;
  for (final MapEntry(key: episode, value: records) in byEpisode.entries) {
    records.sort((a, b) => (a['round'] as int).compareTo(b['round'] as int));
    final engine = GameEngineImpl(random: Random(0));
    final state = engine.createGame(
      gameId: 'clone_$episode',
      players: headlessPlayers,
    );
    engine.startGame(state);
    for (var i = 0; i < records.length; i++) {
      final rec = records[i];
      final ais = (rec['ais'] as List<dynamic>).cast<String>();
      dealRecordedRound(engine, state, rec, i);
      final pending = <Uint8List>[];
      var illegal = false;
      for (final a in rec['actions'] as List<dynamic>) {
        final action = decodeRecordedAction(a as List<dynamic>);
        final request = AgentDecisions.next(engine, state);
        // The player to move (a bomb out of turn is no decision of theirs).
        if (request is TurnRequest &&
            action.playerId == request.playerId &&
            (action is PlayTurnAction || action is PassAction)) {
          final seat = headlessPlayers
              .firstWhere((p) => p.id == request.playerId)
              .seat;
          if (ais[seat].startsWith(ai) && random.nextDouble() < rate) {
            final row = _row(engine.buildSnapshot(state), action, episode);
            if (row != null) pending.add(row);
          }
        }
        try {
          engine.applyAction(state, action);
        } on IllegalActionException {
          // Recorded before a rule fix: the rest of the match no longer
          // replays.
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
      pending.forEach(out.add);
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
