// Value-net training rows from recorded games (`--record-games`, the
// `*.games.jsonl.xz` files in Supabase Storage): replays every round in the
// engine from its deal and actions and, for a sample of play-phase turns,
// writes the player's state features, who holds every card, and how the
// round ended (rl/value/value_data.py --records reads them).
//
//   dart compile exe lib/headless/value_rows_from_records.dart \
//       -o build/bin/value_rows
//   xzcat run.games.jsonl.xz | build/bin/value_rows --rate=0.2 --seed=1
//
// --end-cards=N --end-rate=R: sample turns with at most N cards left in all
// hands at rate R instead (endgame-heavy data).
//
// --playouts=K --noise=E --net=PLAY_NET: also play each sampled turn out K
// times from its position with the bot of PLAY_NET, which picks a uniformly
// random legal play with probability E per turn, and write the mean
// call-free difference as "a" (an averaged label: a single round's outcome
// is a chaotic function of the opening, see rl/value/value_train.py --label=avg).
//
// Output: one JSON header line, {"s": state feature count, "o": view
// columns (0 without --views), "q": move columns (0 without --moves), "a": 1 with --playouts, else 0}, then one
// packed little-endian binary row per position, its fields in this order
// (rl/value/value_data.py reads them with one numpy.frombuffer; JSON rows cost
// the reader ~2/3 of the time):
//   "s": state features, float64 each,
//   "h": 56 int8, holder per card slot: -1 none, 0 left, 1 partner, 2 right,
//   "y": int32 x 2, our round points, theirs,
//   "f": int8, first out (0 self, 1 left, 2 partner, 3 right),
//   "d": int8, double victory (0 us, 1 them, 2 no),
//   "k": int8, the player's team (0 = even seats),
//   "e": int8, 1 on the round's last row, else 0,
//   "l": int8, who finished last (0 self, 1 left, 2 partner, 3 right; -1
//    for a double victory),
//   "v": int32, our minus their round points without the Tichu / Grand
//    Tichu bonuses (the value net's label),
//   "c": 56 int8, per card slot the team that scored it at the round's end
//    (1 the player's team, 0 the other; -1 for all after a double victory,
//    which scores no cards): won tricks stay with their winner's team,
//    except the last player's, which go to the first player out's team,
//    and the last player's hand goes to the opponents,
//   "m": 8 int8, per hand (me, left, partner, right) the fewest plays that
//    empty it and the singles among such plays (_minPlays),
//   "o" (with --views): float64 each, the other players' views (left,
//    partner, right), each their own state features' unseen, history,
//    received and passed blocks (185),
//   "t" (with --moves): 56 int8, per card slot the move that played it
//    (index into "q"), -1 none, below -1 who holds it if the player passed
//    it to them (`MoveSequence.playedAt`),
//   "q" (with --moves): int8 x (moveLimit x moveFieldCount), the round's
//    moves (`encodeMoves`), -1 after the last,
//   "a" (with --playouts): float64, the mean call-free difference (ours
//    minus theirs) of the noisy playouts
//
// The rows of a round are written together and in game order, so a
// trainer can bootstrap each row from the next one (TD-lambda,
// rl/value/value_train.py).
//
// Without --playouts no net runs, so this is far cheaper than self-play. Rounds whose replay
// does not reach the recorded result are skipped, and so is the rest of a
// match after a recorded move the current rules reject (records from
// before a rule fix); both are counted on stderr.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/move_encoder.dart';
import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/engine_state.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/simulation.dart';
import 'package:tichu/game/turn/rules.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/headless/play_options.dart';
import 'package:tichu/headless/recorded_games.dart';

/// What a player knows beyond the cards: unseen counts, history, received
/// and passed cards (blocks of their state features).
List<double> _view(List<double> f) => [
  ...f.sublist(unseenOffset, unseenOffset + unseenFeatureCount),
  ...f.sublist(historyOffset, historyOffset + historyFeatureCount),
  ...f.sublist(receivedOffset, stateFeatureCount),
];

/// Plays [fork] to the round's end on [simulationEngine] with [config]'s
/// bots, a uniformly random legal play with probability [noise] per turn;
/// returns team one's minus team two's points without the call bonuses.
Future<int> _playOut(
  GameEngineState fork,
  BotConfig config,
  double noise,
  Random random,
) async {
  final agents = [for (var seat = 0; seat < 4; seat++) config.build(seat)];
  while (!fork.score.roundComplete) {
    final request = AgentDecisions.next(fork)!;
    final snapshot = GameSnapshot.of(fork);
    final agent = agents[request.seat];
    final GameAction action;
    if (request.decision == Decision.turn && random.nextDouble() < noise) {
      final options = PlayOptions.legal(snapshot, request.seat);
      final i = random.nextInt(options.count);
      action = i < options.turns.length
          ? agent.playActionFor(snapshot, options.turns[i])
          : PassAction(playerId: fork.players[request.seat].id);
    } else {
      action = (await AgentDecisions.resolve(request, agent, snapshot))!;
    }
    simulationEngine.applyAction(fork, action);
  }
  return outcomeFor(fork.score, 0).cardLead;
}

/// The team (0 = even seats) that scored each card slot in the recorded
/// round that ended in [end]; -1 for the Dog, and for every card after a
/// double victory.
List<int> _scoredBy(GameRecordRow record, GameEngineState end) {
  final teams = List<int>.filled(CardKnowledge.slotCount, -1);
  final order = end.score.finishOrder;
  if (end.score.rounds.last.isMatch) return teams;
  void award(List<Card> cards, int team) {
    for (final card in cards) {
      teams[cardSlot(card)] = team;
    }
  }

  award(end.hands[order.last], 1 - order.last % 2);
  final plays = [
    for (final entry in end.roundLog)
      if (!entry.isPass) entry,
  ];
  final trick = <Card>[];
  for (final (i, play) in plays.indexed) {
    if (holdsFace(play.cards, CardFace.dog)) continue;
    trick.addAll(play.cards);
    if (i + 1 < plays.length && plays[i + 1].trickWinner != null) continue;
    // The trick ends here. The Dragon's goes to who it was given to, the
    // last player's to the first one out.
    var winner = play.seat;
    if (play.cards.length == 1 && holdsFace(play.cards, CardFace.dragon)) {
      winner =
          (record['actions'] as List).cast<List<dynamic>>().firstWhere(
                (action) => action[1] == 'd',
              )[2]
              as int;
    }
    award(trick, (winner == order.last ? order.first : winner) % 2);
    trick.clear();
  }
  return teams;
}

final Map<int, (int, int)> _memo = {};

/// Fewest plays that empty a hand, and the fewest singles among such
/// decompositions: (plays, singles). Combos by rank counts ([counts] index
/// = rank, 1 = Mah Jong, 2..14), the Phoenix as a wild card (a single, or
/// one missing card of a pair, triple, full house, straight or pair run).
/// Four of a kind (a bomb) is one play; suits are ignored (a straight flush
/// is a straight). Dog and Dragon are singles of their own.
(int, int) _minPlays(List<int> counts, {required bool phoenix}) {
  var key = phoenix ? 1 : 0;
  for (var r = 1; r <= 14; r++) {
    key = key * 5 + counts[r];
  }
  final hit = _memo[key];
  if (hit != null) return hit;
  var low = 1;
  while (low <= 14 && counts[low] == 0) {
    low++;
  }
  if (low > 14) return phoenix ? (1, 1) : (0, 0);
  var best = (99, 99);
  void consider((int, int) rest, int singles) {
    final c = (rest.$1 + 1, rest.$2 + singles);
    if (c.$1 < best.$1 || (c.$1 == best.$1 && c.$2 < best.$2)) best = c;
  }

  // Take [n] cards of rank [r] (Phoenix filling one when [wild]), recurse,
  // put them back.
  (int, int) sub(List<(int, int)> take, {required bool wild}) {
    for (final (r, n) in take) {
      counts[r] -= n;
    }
    final rest = _minPlays(counts, phoenix: phoenix && !wild);
    for (final (r, n) in take) {
      counts[r] += n;
    }
    return rest;
  }

  final c = counts[low];
  consider(sub([(low, 1)], wild: false), 1);
  if (low >= 2) {
    // pair, triple, bomb, full house with the low rank as triple or pair
    for (final size in [2, 3]) {
      for (final wild in [false, true]) {
        final own = wild ? size - 1 : size;
        if (own < 1 || c < own || (wild && !phoenix)) continue;
        consider(sub([(low, own)], wild: wild), 0);
        for (var t = low + 1; t <= 14; t++) {
          final other = 5 - size; // the full house's other part
          for (final wild2 in [false, true]) {
            if (wild && wild2) continue;
            if (wild2 && !phoenix) continue;
            final need = wild2 ? other - 1 : other;
            if (need < 1 || counts[t] < need) continue;
            consider(sub([(low, own), (t, need)], wild: wild || wild2), 0);
          }
        }
      }
    }
    if (c == 4) consider(sub([(low, 4)], wild: false), 0);
    // pair runs from the low rank
    for (final wild in [false, true]) {
      if (wild && !phoenix) continue;
      final take = <(int, int)>[];
      var usedWild = false;
      for (var r = low; r <= 14; r++) {
        if (counts[r] >= 2) {
          take.add((r, 2));
        } else if (wild && !usedWild && counts[r] >= 1) {
          take.add((r, 1));
          usedWild = true;
        } else {
          break;
        }
        if (take.length >= 2 && (!wild || usedWild)) {
          consider(sub(List.of(take), wild: wild), 0);
        }
      }
    }
  }
  // straights from the low rank (the Phoenix may fill one missing rank)
  for (final wild in [false, true]) {
    if (wild && !phoenix) continue;
    final take = <(int, int)>[];
    var usedWild = false;
    var length = 0;
    for (var r = low; r <= 14; r++) {
      if (counts[r] >= 1) {
        take.add((r, 1));
      } else if (wild && !usedWild && r > low) {
        usedWild = true;
      } else {
        break;
      }
      length++;
      if (length >= 5 && (!wild || usedWild)) {
        consider(sub(List.of(take), wild: wild), 0);
      }
    }
    // the Phoenix extending a straight at its top
    if (wild && !usedWild && length >= 4 && low + length <= 14) {
      consider(sub(List.of(take), wild: true), 0);
    }
  }
  _memo[key] = best;
  return best;
}

/// [_minPlays] of a hand as [plays, singles], counting Dog and Dragon as
/// singles of their own.
List<int> _handPlays(List<Card> hand) {
  final counts = List<int>.filled(15, 0);
  var phoenix = false;
  var extra = 0;
  for (final card in hand) {
    final slot = cardSlot(card);
    if (slot < 52) {
      counts[2 + slot % 13]++;
    } else if (slot == CardKnowledge.mahJongSlot) {
      counts[1]++;
    } else if (slot == CardKnowledge.phoenixSlot) {
      phoenix = true;
    } else {
      extra++; // Dog, Dragon
    }
  }
  final (plays, singles) = _minPlays(counts, phoenix: phoenix);
  return [plays + extra, singles + extra];
}

/// The length of [_view].
const int _viewLength =
    unseenFeatureCount +
    historyFeatureCount +
    stateFeatureCount -
    receivedOffset;

/// A sampled turn of the player at `seat`.
typedef _Position = ({
  int seat,
  List<double> features,
  List<int> holders,
  List<int> plays,
  List<double> views,
  MoveSequence? moves,
  double? average,
});

/// Packs rows (the layout in the header comment).
class _RowWriter {
  _RowWriter({
    required this.views,
    required this.moves,
    required this.playouts,
  }) {
    stdout.writeln(
      jsonEncode({
        's': stateFeatureCount,
        'o': views ? 3 * _viewLength : 0,
        'q': moves ? _moveColumns : 0,
        'a': playouts ? 1 : 0,
      }),
    );
  }

  static const int _moveColumns = moveLimit * moveFieldCount;

  final bool views;
  final bool moves;
  final bool playouts;
  final _row = ByteData(
    8 * (stateFeatureCount + 3 * _viewLength) + _moveColumns + 256,
  );
  var _at = 0;

  void _f64(double x) {
    _row.setFloat64(_at, x, Endian.little);
    _at += 8;
  }

  void _i32(int x) {
    _row.setInt32(_at, x, Endian.little);
    _at += 4;
  }

  void _i8(int x) => _row.setInt8(_at++, x);

  /// Adds the row of [p] to [out]: [end] is how the round ended for the
  /// player, [scoredBy] the team that scored each card slot.
  void add(
    BytesBuilder out,
    _Position p,
    RoundOutcome end,
    List<int> scoredBy, {
    required bool last,
  }) {
    _at = 0;
    final team = p.seat % 2;
    p.features.forEach(_f64);
    p.holders.forEach(_i8);
    _i32(end.us);
    _i32(end.them);
    _i8(end.first);
    _i8(end.doubleWin);
    _i8(team);
    _i8(last ? 1 : 0);
    _i8(end.last);
    _i32(end.cardLead);
    for (final scorer in scoredBy) {
      _i8(
        scorer < 0
            ? -1
            : scorer == team
            ? 1
            : 0,
      );
    }
    p.plays.forEach(_i8);
    if (views) p.views.forEach(_f64);
    if (p.moves case final sequence?) {
      sequence.playedAt.forEach(_i8);
      for (var i = 0; i < moveLimit; i++) {
        for (var j = 0; j < moveFieldCount; j++) {
          _i8(i < sequence.moves.length ? sequence.moves[i][j] : -1);
        }
      }
    }
    if (playouts) _f64(p.average!);
    out.add(Uint8List.fromList(_row.buffer.asUint8List(0, _at)));
  }
}

Future<void> main(List<String> args) async {
  var rate = 0.2;
  var seed = 1;
  var endCards = 0;
  var endRate = 0.0;
  var views = false;
  var moves = false;
  var playouts = 0;
  var noise = 0.01;
  BotConfig? bots;
  for (final arg in args) {
    if (arg.startsWith('--playouts=')) {
      playouts = int.parse(arg.substring('--playouts='.length));
    } else if (arg.startsWith('--noise=')) {
      noise = double.parse(arg.substring('--noise='.length));
    } else if (arg.startsWith('--net=')) {
      bots = BotConfig(
        play: LoadedNet.fromBytes(
          File(arg.substring('--net='.length)).readAsBytesSync(),
        ),
      );
    } else if (arg.startsWith('--rate=')) {
      rate = double.parse(arg.substring('--rate='.length));
    } else if (arg.startsWith('--end-cards=')) {
      endCards = int.parse(arg.substring('--end-cards='.length));
    } else if (arg == '--views') {
      views = true;
    } else if (arg == '--moves') {
      moves = true;
    } else if (arg.startsWith('--end-rate=')) {
      endRate = double.parse(arg.substring('--end-rate='.length));
    } else if (arg.startsWith('--seed=')) {
      seed = int.parse(arg.substring('--seed='.length));
    } else {
      stderr.writeln('Unknown argument: $arg');
      exitCode = 64;
      return;
    }
  }
  if (playouts > 0 && bots == null) {
    stderr.writeln('--playouts needs --net');
    exitCode = 64;
    return;
  }
  final random = Random(seed);
  final writer = _RowWriter(views: views, moves: moves, playouts: playouts > 0);
  final (:rounds, :skipped, :rows) = await convertRecords<_Position>(
    collect: (rows, record, state, _) async {
      final request = AgentDecisions.next(state);
      if (request?.decision != Decision.turn) return;
      final left = state.hands.fold<int>(0, (n, hand) => n + hand.length);
      if (random.nextDouble() >= (left <= endCards ? endRate : rate)) return;
      final seat = request!.seat;
      final snapshot = GameSnapshot.of(state);
      double? average;
      if (playouts > 0) {
        var sum = 0;
        for (var r = 0; r < playouts; r++) {
          sum += await _playOut(state.copy(), bots!, noise, random);
        }
        average = (seat.isEven ? sum : -sum) / playouts;
      }
      rows.add((
        seat: seat,
        features: encodeStateFeatures(snapshot: snapshot, seat: seat),
        holders: holdersAround(state.hands, seat),
        plays: [
          for (var k = 0; k < 4; k++)
            ..._handPlays(state.hands[(seat + k) % 4]),
        ],
        views: [
          if (views)
            for (var k = 1; k <= 3; k++)
              ..._view(
                encodeStateFeatures(snapshot: snapshot, seat: (seat + k) % 4),
              ),
        ],
        moves: moves ? encodeMoves(snapshot, seat) : null,
        average: average,
      ));
    },
    write: (out, rows, record, _, end) {
      final scoredBy = _scoredBy(record, end);
      for (final row in rows) {
        writer.add(
          out,
          row,
          outcomeFor(end.score, row.seat),
          scoredBy,
          last: identical(row, rows.last),
        );
      }
    },
  );
  stderr.writeln(
    'rounds: $rounds replayed, $skipped skipped (illegal under the '
    'current rules or result differs); '
    '$rows rows',
  );
}
