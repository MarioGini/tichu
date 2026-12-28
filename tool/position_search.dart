// Analyses one decision of a stored game with the endgame search: replays
// the game to just before an action and rolls out every move of the player
// to act in re-dealt worlds, as the search does.
//
//   dart run tool/position_search.dart <game-id | round-id | file.json>
//       --step N [--worlds 64] [--uniform]
//
// N is the action number tool/game_record.dart prints (`#208`). Records are
// found as for tool/game_record.dart. The bots are the shipped ones
// (lib/agents/shipped_bots.dart, ShippedBots.config); the worlds are
// re-dealt with the belief model unless --uniform.
//
// Prints the position, the policy's move, for each move the mean round
// result for the mover's team over the worlds and in how many worlds it is
// better / worse than the policy's move, its result with the real hands,
// and what the app's search (v12) picks on its own worlds.
import 'dart:io';
import 'dart:math';

import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/bot_turn_rules.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/agents/nn/tichu_call_actor.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/agents/simulation.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/record/game_record_replay.dart';
import 'package:tichu/game/record/round_log.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import 'src/record_source.dart';

const _usage =
    'Usage: dart run tool/position_search.dart <game-id | round-id | '
    'file.json> --step N [--worlds 64] [--uniform]';

Future<void> main(List<String> args) async {
  int? intArg(String flag) {
    final i = args.indexOf(flag);
    return i >= 0 && i + 1 < args.length ? int.parse(args[i + 1]) : null;
  }

  final step = intArg('--step');
  if (args.isEmpty ||
      args.contains('-h') ||
      args.contains('--help') ||
      step == null) {
    stdout.writeln(_usage);
    if (step == null &&
        args.isNotEmpty &&
        !args.contains('--help') &&
        !args.contains('-h')) {
      exitCode = 64;
    }
    return;
  }
  final worlds = intArg('--worlds') ?? 64;
  final uniform = args.contains('--uniform');

  final loaded = await loadRecord(args.first);
  if (loaded == null) {
    exitCode = 1;
    return;
  }
  final record = loaded.record;
  final rounds = switch (record['log']) {
    final List<Object?> log => log.cast<String>(),
    _ => null,
  };
  if (rounds == null) {
    stderr.writeln('Only format-3 records (one log per round) replay');
    exitCode = 1;
    return;
  }
  final players = [
    for (final p in (record['players']! as List).cast<Map<String, Object?>>())
      GamePlayer(
        id: p['id']! as String,
        name: p['name']! as String,
        seat: p['seat']! as int,
        type: PlayerType.automated,
      ),
  ]..sort((a, b) => a.seat - b.seat);
  // The action #step must be an on-turn play or pass.
  final names = [for (final player in players) player.name];
  final allSteps = [for (final r in rounds) ...replayRoundLog(r, names)];
  if (step < 1 || step > allSteps.length) {
    stderr.writeln('No action #$step: the record has ${allSteps.length}');
    exitCode = 1;
    return;
  }
  final target = allSteps[step - 1];
  if (target.kind != RoundLogKind.play && target.kind != RoundLogKind.pass) {
    stderr.writeln('#$step is not a play or pass: ${target.text}');
    exitCode = 1;
    return;
  }
  final state = replayGameRecord(
    engine: simulationEngine,
    players: players,
    rounds: rounds,
    gameId: record['id']! as String,
    targetScore: (record['targetScore'] as int?) ?? 1000,
    before: step,
  );
  if (state.phase != GamePhase.play ||
      state.pendingDragonGiveBy != null ||
      state.currentSeat != target.seat) {
    stderr.writeln('#$step is not an on-turn decision: ${target.text}');
    exitCode = 1;
    return;
  }

  final seat = state.currentSeat;
  final me = players[seat];
  final score = state.score;
  stdout.writeln(
    '#$step: ${me.name} to act; score '
    '${score.teamOneTotal}:${score.teamTwoTotal}',
  );
  for (final p in state.players) {
    final call = score.tichuCalls[p.seat];
    stdout.writeln(
      '  ${p.name.padRight(8)} ${_cards(state.hands[p.seat])}'
      '${call == TichuCall.none ? '' : '  (${call.name})'}',
    );
  }
  final table = state.deck.turn.cards;
  stdout.writeln(
    table.isEmpty
        ? '  on lead'
        : '  on the table: ${_cards(table)} by ${names[state.lastPlayedBy!]}',
  );

  final bots = _shippedBots();
  final rollout = bots.plain.build;
  final agent = bots.plain.build(seat);
  final snapshot = GameSnapshot.of(state);
  final policy = await agent.selectTurn(snapshot);
  final options = searchableActions(snapshot, seat);
  if (options == null) {
    stdout.writeln('Policy: ${_label(policy)} (forced or finishing move)');
    return;
  }
  final actions = <GameAction>[
    for (final turn in options.turns) agent.playActionFor(snapshot, turn),
    if (options.canPass) PassAction(playerId: me.id),
  ];
  final chosen = actions.indexWhere((action) => _sameMove(action, policy));

  final random = Random(EndgameSearcher.searchSeed(state, seat));
  final holders = uniform
      ? null
      : bots.belief.holderProbabilities(snapshot, seat);
  final deals = [
    for (var w = 0; w < worlds; w++)
      dealUnseen(state, seat, random, holders: holders),
  ];
  // Points for the mover's team, by world and action.
  Future<List<List<double>>> play(List<Deal> deals) async {
    final leads = await EndgameSearcher.rollOutWorlds(
      state,
      deals,
      actions,
      rollout,
    );
    if (seat.isEven) return leads;
    return [
      for (final row in leads) [for (final lead in row) -lead],
    ];
  }

  final values = await play(deals);
  final real = (await play([state.hands])).single;

  stdout.writeln(
    "\nPolicy: ${_label(policy)}. Round result for ${me.name}'s team, "
    '$worlds ${uniform ? 'uniform' : 'belief'} worlds:',
  );
  stdout.writeln(
    '  ${'move'.padRight(18)}${'mean'.padLeft(8)}  better/worse  real hands',
  );
  for (final (i, action) in actions.indexed) {
    final column = [for (final row in values) row[i]];
    final mean = column.reduce((a, b) => a + b) / column.length;
    var better = 0;
    var worse = 0;
    for (final row in values) {
      if (row[i] > row[chosen]) better++;
      if (row[i] < row[chosen]) worse++;
    }
    final mark = i == chosen ? '*' : ' ';
    stdout.writeln(
      '$mark ${_label(action).padRight(18)}'
      '${mean.toStringAsFixed(1).padLeft(8)}  '
      '${'+$better -$worse'.padLeft(12)}  '
      '${real[i].toStringAsFixed(0)}',
    );
  }
  // The app's search on its own worlds (v12: the value search, value-net
  // leaves).
  final searches = [('Search as shipped (v12)', ShippedBots.valueSearch)];
  for (final (label, search) in searches) {
    final searcher = EndgameSearcher(
      rolloutAgent: rollout,
      belief: bots.belief,
      value: search.leafAfter == null ? null : bots.value,
    );
    final searchAgent = bots.plain.withEndgameSearch(search).build(seat);
    final move = await searchAgent.selectTurn(snapshot);
    final refined = await searcher.refine(
      state: state.copy(),
      agent: searchAgent,
      chosen: move,
    );
    final ran = searcher.searches + searcher.solves > 0;
    stdout.writeln(
      '$label: ${_label(refined)}'
      '${ran ? '' : ' (the search does not apply here)'}',
    );
  }
}

/// The app's bot without its search ([ShippedBots.config]), the belief
/// model and the value net.
({BotConfig plain, BeliefModel belief, LeafEvaluator value}) _shippedBots() {
  LoadedNet net(String asset) =>
      LoadedNet.fromBytes(File(asset).readAsBytesSync());
  return (
    plain: ShippedBots.config(
      play: net(ShippedBots.playPolicyAsset),
      tichuActor: TichuCallActor.fromBytes(
        File(ShippedBots.tichuActorAsset).readAsBytesSync(),
      ),
      search: null,
      simdInference: true,
    ),
    belief: BeliefModel.fromSafetensorsBytes(
      File(ShippedBots.beliefAsset).readAsBytesSync(),
    ),
    value: loadLeafEvaluator(File(ShippedBots.valueAsset).readAsBytesSync()),
  );
}

/// Card labels; a Phoenix in a combination with the rank it stands for.
String _cards(Iterable<Card> cards) => cards
    .map(
      (c) => c.face == CardFace.phoenix && c.value >= 2
          ? 'Phoenix(${c.value.toStringAsFixed(0)})'
          : cardIndexLabel(cardIndex(c)),
    )
    .join(' ');

bool _sameMove(GameAction a, GameAction b) => switch ((a, b)) {
  (PassAction(), PassAction()) => true,
  (final PlayTurnAction x, final PlayTurnAction y) =>
    Hand(x.cards) == Hand(y.cards) && _phoenixValue(x) == _phoenixValue(y),
  _ => false,
};

double? _phoenixValue(PlayTurnAction play) => [
  for (final c in play.cards)
    if (c.face == CardFace.phoenix) c.value,
].firstOrNull;

String _label(GameAction action) =>
    action is PlayTurnAction ? _cards(action.cards) : 'pass';
