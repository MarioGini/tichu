// Whether a deeper search knows better moves than the play net: what a net
// trained on its choices could learn (rl/README.md, "Is the search a
// teacher?").
//
//   dart compile exe lib/headless/search_check.dart -o build/bin/search_check
//   xzcat run.games.jsonl.xz | build/bin/search_check --rate=0.02 \
//       --net=PLAY_NET --search=budget=56 --search=budget=448,leaf=none
//
// Replays recorded games and, at a sample of the decisions with a choice,
// lets the net and every --search choose. A move that differs from the
// net's is judged against it with the real hands, which no search sees: both
// are played out by the net on every seat, once greedily and --playouts
// times with its moves drawn at --temperature. One such pair is noisy, but
// over many decisions the mean is unbiased, whatever the belief and value
// nets get wrong.
//
// --search: the shipped search without its one-on-one solver, with
// `budget=N` rollouts, `leaf=N` actions per rollout (`none`: to the round's
// end) and `actions=N` candidates.
//
// Output: a JSON line per decision: "cards" in hand, "lead" (nothing on the
// table), "options", and per search null (the net's move) or its [greedy,
// sampled] advantage over the net's move, in points as the search counts
// them (MatchChance.lead). rl/eval/search_check.py sums them up.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/bot_turn_rules.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/nn/policy_sampling.dart';
import 'package:tichu/agents/player_agent.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/agents/tichu_ai.dart';
import 'package:tichu/game/engine_state.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/headless/ai_specs.dart';
import 'package:tichu/headless/native_mlp_kernel.dart';
import 'package:tichu/headless/native_transformer_kernel.dart';
import 'package:tichu/headless/recorded_games.dart';

/// The shipped search with the settings in [text] (`budget=448,leaf=none`).
EndgameSearch _search(String text) {
  const shipped = ShippedBots.valueSearch;
  var budget = shipped.halvingBudget;
  var leaf = shipped.leafAfter;
  var actions = shipped.maxActions;
  for (final part in text.split(',')) {
    final [key, value] = part.split('=');
    switch (key) {
      case 'budget':
        budget = int.parse(value);
      case 'leaf':
        leaf = value == 'none' ? null : int.parse(value);
      case 'actions':
        actions = int.parse(value);
      default:
        throw FormatException('--search=$text: unknown setting $key');
    }
  }
  return EndgameSearch(
    halvingBudget: budget,
    leafAfter: leaf,
    maxActions: actions,
    maxCards: shipped.maxCards,
    beliefWorlds: shipped.beliefWorlds,
    sampler: shipped.sampler,
    priorWeight: shipped.priorWeight,
    priorScale: shipped.priorScale,
    minZ: shipped.minZ,
    margin: shipped.margin,
  );
}

Future<void> main(List<String> args) async {
  var net = ShippedBots.playPolicyAsset;
  String? kernelPath;
  var bf16 = false;
  var rate = 0.02;
  var seed = 1;
  var playouts = 8;
  var temperature = 5.0;
  final searches = <String>[];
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
      case '--playouts':
        playouts = int.parse(value);
      case '--temperature':
        temperature = double.parse(value);
      case '--search':
        searches.add(value);
      default:
        stderr.writeln('Unknown argument: $arg');
        exitCode = 64;
        return;
    }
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
  final sampled = BotConfig(
    play: plain.play,
    schupfNet: plain.schupfNet,
    simdInference: plain.simdInference,
    playScorer: plain.playScorer,
    tichuActor: plain.tichuActor,
    grandActor: plain.grandActor,
    playSampling: PolicySampling(temperature: temperature, random: random),
  );
  final value = ai.search!.value;
  final bots = [
    for (final text in searches) ai.bot.withEndgameSearch(_search(text)),
  ];

  /// What each of [actions] is worth to [seat]'s team with the real hands:
  /// greedy, and the mean of the sampled playouts.
  Future<List<(double, double)>> judge(
    GameEngineState state,
    int seat,
    List<GameAction> actions,
  ) async {
    final hands = [...state.hands];
    Future<List<List<double>>> play(AgentFactory bots, int times) =>
        EndgameSearcher.rollOutWorlds(
          state,
          List.filled(times, hands),
          actions,
          bots,
          randomAgents: times > 1,
          value: value,
        );
    final greedy = await play(plain.build, 1);
    final drawn = await play(sampled.build, playouts);
    final sign = seat.isEven ? 1 : -1;
    return [
      for (var k = 0; k < actions.length; k++)
        (
          sign * greedy.single[k],
          sign * drawn.fold(0.0, (sum, row) => sum + row[k]) / playouts,
        ),
    ];
  }

  final counts = await convertRecords<Map<String, Object?>>(
    collect: (rows, record, state, action) async {
      if (action is! PlayTurnAction && action is! PassAction) return;
      final seat = state.currentSeat;
      if (state.seatOf(action.playerId) != seat) return;
      if (random.nextDouble() >= rate) return;
      final snapshot = GameSnapshot.of(state);
      final options = searchableActions(snapshot, seat);
      if (options == null) return;
      final count = options.turns.length + (options.canPass ? 1 : 0);
      if (count < 2) return;
      final chosen = await plain.build(seat).selectTurn(snapshot);
      final moves = <GameAction>[
        for (final bot in bots)
          await EndgameSearcher(
            rolloutAgent: plain.build,
            belief: ai.search!.belief,
            value: value,
          ).refine(state: state, agent: bot.build(seat), chosen: chosen),
      ];
      // The search returns `chosen` itself when it keeps the net's move.
      final differs = moves.any((move) => !identical(move, chosen));
      final worth = differs
          ? await judge(state, seat, [chosen, ...moves])
          : const <(double, double)>[];
      rows.add({
        'cards': state.hands[seat].length,
        'lead': state.deck.turn.cards.isEmpty,
        'options': count,
        'searches': [
          for (final (i, move) in moves.indexed)
            if (identical(move, chosen))
              null
            else
              [worth[i + 1].$1 - worth[0].$1, worth[i + 1].$2 - worth[0].$2],
        ],
      });
    },
    write: (out, rows, record, round, end) {
      for (final row in rows) {
        out.add(utf8.encode('${jsonEncode(row)}\n'));
      }
    },
  );
  stderr.writeln(
    'rounds=${counts.rounds} skipped=${counts.skipped} '
    'decisions=${counts.rows}',
  );
}
