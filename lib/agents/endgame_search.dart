import 'dart:math';

import 'package:tichu/agents/bot_agent.dart';
import 'package:tichu/agents/bot_turn_rules.dart';
import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/endgame_table.dart';
import 'package:tichu/agents/halving_search.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/agents/match_chance.dart';
import 'package:tichu/agents/matched_dealer.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/agents/partner_convention.dart';
import 'package:tichu/agents/tichu_ai.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/player_agent.dart';
import 'package:tichu/game/playout_table.dart';
import 'package:tichu/game/simulation.dart';
import 'package:tichu/game/turn/tichu_data.dart';

export 'package:tichu/agents/matched_dealer.dart'
    show
        Deal,
        MatchedDealer,
        StructureFilter,
        UnseenCards,
        WorldDealer,
        WorldSampler;

/// Settings of the decision-time endgame search (see [EndgameSearcher]).
class EndgameSearch {
  /// Search only decisions with at most this many cards in hand.
  final int maxCards;

  /// Required mean advantage (round points) over the policy's move.
  final double margin;

  /// At most this many actions are rolled out: the policy's move, pass,
  /// and the plays with the highest Q.
  final int maxActions;

  /// Solve one-on-one endgames exactly ([EndgameTable]); falls back to the
  /// world search when the search visits more than [solveBudget] nodes.
  final bool solveOneOnOne;
  final int solveBudget;

  /// Solve only when the two hands hold at most this many cards together
  /// (at most 23). In play 21-23 cards take about 15 ms on one native
  /// core, rarely more than 0.2 s; fewer cards far less. A search stops
  /// after [solveBudget] nodes (1 000 000: about 0.15 s native, 0.25 s on
  /// the web).
  final int solveMaxCards;

  /// Re-deal the worlds with the searcher's card-location model
  /// ([EndgameSearcher.belief]) instead of uniformly.
  final bool beliefWorlds;

  /// How [beliefWorlds] deals from the belief: card by card (the default,
  /// v10's), matched to its marginals ([MatchedDealer]), matched and
  /// filtered by the net's structure heads ([StructureFilter]), or as whole
  /// hands (`HandDealer`; the app's, `ShippedBots.valueSearch`).
  final WorldSampler sampler;

  /// Rollouts per searched decision for [sequentialHalving]. The budget
  /// flows to the moves
  /// still in contention, so a search can afford more candidates
  /// ([maxActions]) and larger hands ([maxCards]).
  final int halvingBudget;

  /// Weight of the net's scores in the halving score: pulls few-sample
  /// means toward the net (0 = samples only). Points per point of the
  /// net's Q with [PriorScale.points], points per standard deviation of
  /// the decision's scores with [PriorScale.standardized].
  final double priorWeight;

  /// How the halving search reads the net's scores ([PriorScale]).
  final PriorScale priorScale;

  /// A halving challenger must beat the policy's move by this many standard
  /// errors of the paired difference, besides [margin] (0 = margin only).
  final double minZ;

  /// Truncated rollouts: stop each playout at the first turn after this
  /// many actions and let the value net ([EndgameSearcher.value]) estimate
  /// the rest of the round (null = play to the end).
  final int? leafAfter;

  /// The searching team's partner-passing convention: worlds must keep the
  /// partner's high-card promise ([conventionAccept]).
  final PartnerConvention partnerConvention;

  const EndgameSearch({
    required this.halvingBudget,
    this.partnerConvention = PartnerConvention.none,
    this.priorWeight = 0,
    this.priorScale = PriorScale.points,
    this.minZ = 0,
    this.leafAfter,
    this.maxCards = 5,
    this.margin = 10,
    this.maxActions = 7,
    this.solveOneOnOne = false,
    this.solveBudget = 1000000,
    this.solveMaxCards = 23,
    this.beliefWorlds = false,
    this.sampler = WorldSampler.sequential,
  });

  EndgameSearch copyWith({
    int? maxCards,
    double? margin,
    int? maxActions,
    bool? solveOneOnOne,
    int? solveBudget,
    int? solveMaxCards,
    bool? beliefWorlds,
    WorldSampler? sampler,
    int? halvingBudget,
    double? priorWeight,
    PriorScale? priorScale,
    double? minZ,
    int? leafAfter,
    PartnerConvention? partnerConvention,
  }) => EndgameSearch(
    partnerConvention: partnerConvention ?? this.partnerConvention,
    halvingBudget: halvingBudget ?? this.halvingBudget,
    priorWeight: priorWeight ?? this.priorWeight,
    priorScale: priorScale ?? this.priorScale,
    minZ: minZ ?? this.minZ,
    leafAfter: leafAfter ?? this.leafAfter,
    maxCards: maxCards ?? this.maxCards,
    margin: margin ?? this.margin,
    maxActions: maxActions ?? this.maxActions,
    solveOneOnOne: solveOneOnOne ?? this.solveOneOnOne,
    solveBudget: solveBudget ?? this.solveBudget,
    solveMaxCards: solveMaxCards ?? this.solveMaxCards,
    beliefWorlds: beliefWorlds ?? this.beliefWorlds,
    sampler: sampler ?? this.sampler,
  );

  @override
  String toString() =>
      'EndgameSearch(maxCards: $maxCards, margin: $margin, '
      'maxActions: $maxActions, solveOneOnOne: $solveOneOnOne, '
      'solveBudget: $solveBudget, halvingBudget: $halvingBudget, '
      'priorWeight: $priorWeight, priorScale: ${priorScale.name}, '
      'minZ: $minZ, leafAfter: $leafAfter, '
      'partnerConvention: $partnerConvention, '
      'beliefWorlds: $beliefWorlds, sampler: ${sampler.name})';
}

/// The other players' hands with the cards [seat] cannot see in [state]
/// dealt anew: every hand size stays, and so do the cards the actor passed
/// in this round's schupf that the receiver still holds; the other unseen
/// cards are dealt uniformly at random. They are put in a fixed order
/// before shuffling, so the deal depends only on [random] and what the
/// actor knows (not on where the cards really are).
///
/// With [holders] (`holders[slot][k]`, k = 0 left opponent, 1 partner,
/// 2 right opponent, from [BeliefModel]) each card goes to a player in
/// proportion to that probability times the room left in their hand,
/// instead of uniformly: the deal reflects what the play revealed. With
/// [dealer] (built for the same state and actor) the pool is dealt by it
/// instead.
Deal dealUnseen(
  GameEngineState state,
  int seat,
  Random random, {
  List<List<double>>? holders,
  WorldDealer? dealer,
  bool Function(Deal deal)? accept,
  int tries = 64,
}) {
  if (accept != null) {
    // Rejection sampling; the last deal when none is accepted (a promise
    // the deal cannot keep, e.g. an opponent passed the partner a high
    // card).
    if (tries < 1) throw ArgumentError.value(tries, 'tries', 'at least 1');
    late Deal deal;
    for (var t = 0; t < tries; t++) {
      deal = dealUnseen(state, seat, random, holders: holders, dealer: dealer);
      if (accept(deal)) return deal;
    }
    return deal;
  }
  if (dealer != null) return dealer.deal(random);
  final unseen = UnseenCards.of(state, seat);
  final pool = unseen.pool..shuffle(random);
  final dealt = [
    for (final hand in unseen.known) [...hand],
  ];
  if (holders == null) {
    var next = 0;
    for (final other in unseen.others) {
      dealt[other].addAll(pool.getRange(next, next += unseen.room[other]));
    }
    return dealt;
  }
  final room = [...unseen.room];
  for (final card in pool) {
    final odds = holders[cardSlot(card)];
    // Room in the hand keeps the deal feasible; the belief tilts it.
    double weight(int other) =>
        (odds[unseen.relative(other)] + 1e-3) * room[other];
    final open = [
      for (final other in unseen.others)
        if (room[other] > 0) other,
    ];
    var total = 0.0;
    for (final other in open) {
      total += weight(other);
    }
    var x = random.nextDouble() * total;
    final pick = open.firstWhere(
      (other) => (x -= weight(other)) <= 0,
      orElse: () => open.last,
    );
    dealt[pick].add(card);
    room[pick]--;
  }
  return dealt;
}

/// The deals that keep the partner's high-card promise under [convention]
/// (null when there is none to keep): the partner's high cards after the
/// schupf, i.e. those in their hand in the deal and those they played this
/// round, minus the ones [seat] passed them, must match what the card
/// they passed [seat] promised.
///
/// High cards the opponents passed the partner are unknown and counted as
/// the partner's own. When the cards the partner already played break an
/// upper bound (an opponent must have passed them a high card), the promise
/// cannot be read any more and there is no filter. Neither is there for a
/// human partner: people do not know the bots' convention, so their pass
/// promises nothing.
bool Function(Deal deal)? conventionAccept(
  GameEngineState state,
  int seat,
  PartnerConvention convention,
) {
  if (convention == PartnerConvention.none) return null;
  final partner = (seat + 2) % 4;
  if (state.players[partner].type != PlayerType.automated) return null;
  final calls = state.score.tichuCalls;
  if (!convention.appliesTo(calls[partner], calls[seat])) return null;
  final received = state.schupf[partner]?.toPartner;
  if (received == null) return null;
  final promise = convention.promise(received);
  final played = PartnerConvention.highCards([
    for (final e in state.roundLog)
      if (e.seat == partner) ...e.cards,
  ]);
  final given = state.schupf[seat]?.toPartner;
  final gift = given != null && PartnerConvention.isHighCard(given) ? 1 : 0;
  if (!PartnerConvention.keepsSoFar(promise, played - gift)) return null;
  return (deal) => PartnerConvention.keeps(
    promise,
    PartnerConvention.highCards(deal[partner]) + played - gift,
  );
}

/// Plays worlds out somewhere else (the app: worker isolates or web
/// workers that hold the rollout bots and the value net). [rollOut]
/// returns what [EndgameSearcher.rollOutWorlds] returns for the same
/// arguments with those bots and that value net.
abstract interface class RolloutWorkers {
  /// Number of workers: a search splits its deals in up to this many
  /// batches; the pool hands each to its least busy worker.
  int get size;

  Future<List<List<double>>> rollOut(
    GameEngineState base,
    List<Deal> deals,
    List<GameAction> actions, {
    int? leafAfter,
  });
}

/// Decision-time endgame search, run by a driver that owns the game state
/// (the headless simulator, the app's `AiTurnRunner`).
///
/// For an on-turn play decision of a [BotAgent] with
/// [BotAgent.endgameSearch] set, at most `maxCards` cards in hand, two
/// or more actions and no finishing move, it rolls out every action
/// (capped) in re-deals of the unseen cards ([dealUnseen]) with fresh bots
/// from [rolloutAgent] playing all four seats, shares the rollouts out by
/// [sequentialHalving], and switches from the policy's move to another one
/// that beats it clearly.
///
/// The rollouts call the agents directly (never the searcher), so the
/// rollout bots play plain and the search cannot recurse. The worlds use a
/// Random seeded from what the decider knows, so the search is
/// deterministic.
class EndgameSearcher implements DecisionSearch {
  /// Fresh agents for the rollouts, by seat.
  final AgentFactory rolloutAgent;

  /// Whether a [rolloutAgent] draws its moves at random: then every playout
  /// asks it anew instead of reading [PlayoutTable].
  final bool randomRollouts;

  /// Yield to the event loop between rollouts (keeps the app's UI
  /// responsive while a bot thinks).
  final bool yieldBetweenRollouts;

  /// Decisions searched, moves changed, and time spent searching.
  int searches = 0;
  int switches = 0;
  int rollouts = 0;

  /// One-on-one endgames solved exactly, moves changed by the solver, and
  /// solver give-ups (tree too large).
  int solves = 0;
  int solveSwitches = 0;
  int solveGiveUps = 0;

  final Stopwatch stopwatch = Stopwatch();

  /// Card-location model for [EndgameSearch.beliefWorlds].
  final BeliefModel? belief;

  /// Rolls the worlds out in batches on these workers (the app: worker
  /// isolates); null = one after another here. The worlds are dealt
  /// before, so the result does not depend on it.
  final RolloutWorkers? workers;

  /// Perfect-information evaluator for truncated rollouts
  /// ([EndgameSearch.leafAfter]).
  final LeafEvaluator? value;

  EndgameSearcher({
    required this.rolloutAgent,
    this.randomRollouts = false,
    this.yieldBetweenRollouts = false,
    this.belief,
    this.workers,
    this.value,
  });

  /// The action to play instead of [chosen] (which [agent] picked in
  /// [state]); [chosen] itself when the search does not apply or finds
  /// nothing clearly better.
  @override
  Future<GameAction> refine({
    required GameEngineState state,
    required PlayerAgent agent,
    required GameAction chosen,
  }) async {
    if (agent is! BotAgent) return chosen;
    final config = agent.endgameSearch;
    if (config == null) return chosen;
    if (chosen is! PlayTurnAction && chosen is! PassAction) return chosen;
    final seat = agent.seat;
    if (state.currentSeat != seat) return chosen;
    final maxSolve = min(config.solveMaxCards, 23);
    if (config.solveOneOnOne &&
        EndgameTable.applies(state, seat, maxCards: maxSolve)) {
      stopwatch.start();
      try {
        // Among the best actions the policy's own, else the longest play.
        final solved = EndgameTable(
          maxCards: maxSolve,
          nodeBudget: config.solveBudget,
        ).best(state, seat, prefer: (a) => _sameAction(a, chosen));
        if (solved != null) {
          solves++;
          if (!_sameAction(solved.action, chosen)) {
            solveSwitches++;
            return solved.action;
          }
          return chosen;
        }
        solveGiveUps++;
      } finally {
        stopwatch.stop();
      }
    }
    if (state.hands[seat].length > config.maxCards) return chosen;

    final snapshot = GameSnapshot.of(state);
    final options = searchableActions(snapshot, seat);
    if (options == null) return chosen;
    final turns = options.turns;
    final count = turns.length + (options.canPass ? 1 : 0);
    if (count < 2) return chosen;

    var chosenIndex = -1;
    if (chosen is PassAction) {
      if (options.canPass) chosenIndex = turns.length;
    } else if (chosen is PlayTurnAction) {
      final key = slotKey(chosen.cards);
      for (var i = 0; i < turns.length && chosenIndex < 0; i++) {
        if (slotKey(turns[i].cards) == key) chosenIndex = i;
      }
    }
    if (chosenIndex < 0) return chosen;

    stopwatch.start();
    try {
      searches++;
      final indices = _candidates(
        agent,
        snapshot,
        turns,
        canPass: options.canPass,
        chosenIndex: chosenIndex,
        maxActions: config.maxActions,
      );
      return await _halving(
        state: state,
        snapshot: snapshot,
        agent: agent,
        config: config,
        turns: turns,
        canPass: options.canPass,
        indices: indices,
        chosenIndex: chosenIndex,
        chosen: chosen,
      );
    } finally {
      stopwatch.stop();
    }
  }

  /// The [EndgameSearch.halvingBudget] search: [sequentialHalving] over
  /// the candidate [indices] (into [turns], then pass), each evaluated by a
  /// playout in belief-weighted re-deals, optionally truncated by the value
  /// net.
  Future<GameAction> _halving({
    required GameEngineState state,
    required GameSnapshot snapshot,
    required BotAgent agent,
    required EndgameSearch config,
    required List<TichuTurn> turns,
    required bool canPass,
    required List<int> indices,
    required int chosenIndex,
    required GameAction chosen,
  }) async {
    final seat = agent.seat;
    final actions = [
      for (final i in indices)
        if (i == chosenIndex)
          chosen
        else if (i >= turns.length)
          PassAction(playerId: snapshot.players[seat].id)
        else
          agent.playActionFor(snapshot, turns[i]),
    ];
    final q = agent.playPolicy.pointValues(snapshot, turns, canPass: canPass);
    final random = Random(searchSeed(state, seat));
    final (:holders, :dealer, :accept) = _dealing(
      state,
      snapshot,
      seat,
      config,
      random,
    );
    final deals = <Deal>[];

    /// Values as this team's lead.
    Future<List<List<double>>> evaluate(
      List<int> worlds,
      List<int> which,
    ) async {
      while (deals.length <= worlds.last) {
        deals.add(
          dealUnseen(
            state,
            seat,
            random,
            holders: holders,
            dealer: dealer,
            accept: accept,
          ),
        );
      }
      rollouts += worlds.length * which.length;
      final leads = await _rollOutWorlds(
        state,
        [for (final w in worlds) deals[w]],
        [for (final k in which) actions[k]],
        leafAfter: config.leafAfter,
      );
      return seat.isEven
          ? leads
          : [
              for (final row in leads) [for (final lead in row) -lead],
            ];
    }

    final result = await sequentialHalving(
      count: indices.length,
      incumbent: indices.indexOf(chosenIndex),
      budget: config.halvingBudget,
      evaluate: evaluate,
      prior: [for (final i in indices) q[i]],
      priorWeight: config.priorWeight,
      priorScale: config.priorScale,
      margin: config.margin,
      minZ: config.minZ,
    );
    if (result.pick == indices.indexOf(chosenIndex)) return chosen;
    switches++;
    return actions[result.pick];
  }

  /// [rollOutWorlds] here or, with [workers], split over them.
  Future<List<List<double>>> _rollOutWorlds(
    GameEngineState base,
    List<Deal> deals,
    List<GameAction> actions, {
    int? leafAfter,
  }) async {
    final pool = workers;
    if (pool == null || pool.size < 2 || deals.length < 2) {
      return rollOutWorlds(
        base,
        deals,
        actions,
        rolloutAgent,
        randomAgents: randomRollouts,
        leafAfter: leafAfter,
        value: value,
        yieldBetweenRollouts: yieldBetweenRollouts,
      );
    }
    // One batch per worker (one request per deal was slower: the state
    // is encoded per request on the web).
    final batches = min(pool.size, deals.length);
    final results = await Future.wait([
      for (var b = 0; b < batches; b++)
        pool.rollOut(
          base,
          [for (var w = b; w < deals.length; w += batches) deals[w]],
          actions,
          leafAfter: leafAfter,
        ),
    ]);
    return [
      for (var w = 0; w < deals.length; w++) results[w % batches][w ~/ batches],
    ];
  }

  /// Plays each of [actions] out in [base] with each of [deals] with bots
  /// from [agentFor], one per seat for all the playouts (each starts in this
  /// round's play phase, so a bot has nothing to carry from one to the
  /// next): `leads[world][action]`, team one's round points minus team
  /// two's or, with [value], its [MatchChance.lead]. With [leafAfter], a
  /// rollout stops at the first turn after that many actions and [value]
  /// estimates the round from there (all leaves in one batch). Unless they
  /// are [randomAgents], a bot is asked once for the same hand after the
  /// same actions ([PlayoutTable]).
  static Future<List<List<double>>> rollOutWorlds(
    GameEngineState base,
    List<Deal> deals,
    List<GameAction> actions,
    AgentFactory agentFor, {
    bool randomAgents = false,
    int? leafAfter,
    LeafEvaluator? value,
    bool yieldBetweenRollouts = false,
  }) async {
    if (leafAfter != null && value == null) {
      throw ArgumentError.value(value, 'value', 'leafAfter needs a value net');
    }
    final leads = [
      for (final _ in deals) List<double>.filled(actions.length, 0),
    ];
    final chance = value == null ? null : MatchChance.of(base.score, 0);
    final agents = [for (var seat = 0; seat < 4; seat++) agentFor(seat)];
    final table = PlayoutTable.instance;
    final root = table.root();
    final starts = [for (final action in actions) table.after(root, action)];
    // Playouts that end in the same position share an estimate: by the
    // position's node, its place among [distinct].
    final places = <int, int>{};
    final distinct = <GameEngineState>[];
    final leaves = <({int world, int action, int place})>[];
    final forks = <GameEngineState>[];
    for (final (w, deal) in deals.indexed) {
      for (final (k, action) in actions.indexed) {
        final fork = _fork(base, deal);
        forks.add(fork);
        simulationEngine.applyAction(fork, action);
        final node = await playOutToLeaf(
          fork,
          agents,
          leafAfter: leafAfter,
          table: table,
          reuse: !randomAgents,
          node: starts[k],
        );
        if (yieldBetweenRollouts) await Future<void>.delayed(Duration.zero);
        final score = fork.score;
        if (score.roundComplete) {
          final (one, two) = (score.teamOneRound, score.teamTwoRound);
          leads[w][k] =
              chance?.lead(one.toDouble(), two.toDouble()) ??
              (one - two).toDouble();
          _forks.add(forks.removeLast());
        } else {
          final place = places.putIfAbsent(
            table.position(node, fork.hands),
            () {
              distinct.add(fork);
              return distinct.length - 1;
            },
          );
          leaves.add((world: w, action: k, place: place));
        }
      }
    }
    if (leaves.isNotEmpty) {
      final estimates = value!.leads([
        for (final fork in distinct) (GameSnapshot.of(fork), fork.currentSeat),
      ]);
      for (final leaf in leaves) {
        final estimate = estimates[leaf.place];
        leads[leaf.world][leaf.action] = distinct[leaf.place].currentSeat.isEven
            ? estimate
            : -estimate;
      }
    }
    _forks.addAll(forks);
    return leads;
  }

  /// States of finished playouts, for the next ones to reuse. A playout
  /// takes its state out, so searches that take turns on an isolate never
  /// share one.
  static final List<GameEngineState> _forks = [];

  /// A copy of [base] with the hands of [deal].
  static GameEngineState _fork(GameEngineState base, Deal deal) {
    if (_forks.isNotEmpty && !_sameGame(_forks.last, base)) _forks.clear();
    final fork = _forks.isEmpty ? base.copy() : _forks.removeLast()
      ..copyFrom(base);
    for (var seat = 0; seat < 4; seat++) {
      refill(fork.hands[seat], deal[seat]);
    }
    return fork;
  }

  /// Whether a state of [a]'s game may become a copy of [b]
  /// ([GameEngineState.copyFrom] leaves the game and its players alone).
  static bool _sameGame(GameEngineState a, GameEngineState b) {
    if (a.gameId != b.gameId) return false;
    for (var seat = 0; seat < 4; seat++) {
      if (!identical(a.players[seat], b.players[seat])) return false;
    }
    return true;
  }

  /// How a decision deals its worlds: the belief's holder probabilities
  /// (null: uniformly), the dealer for [EndgameSearch.sampler]
  /// (null: card by card), and the test a deal must pass: the partner's
  /// promise ([conventionAccept]) and, for [WorldSampler.structured], the
  /// belief's structure heads ([StructureFilter], seeded from [random]).
  ({
    List<List<double>>? holders,
    WorldDealer? dealer,
    bool Function(Deal deal)? accept,
  })
  _dealing(
    GameEngineState state,
    GameSnapshot snapshot,
    int seat,
    EndgameSearch config,
    Random random,
  ) {
    final promise = conventionAccept(state, seat, config.partnerConvention);
    final belief = this.belief;
    if (!config.beliefWorlds || belief == null) {
      return (holders: null, dealer: null, accept: promise);
    }
    if (config.sampler == WorldSampler.hands) {
      final unseen = UnseenCards.of(state, seat);
      return (
        holders: null,
        dealer: belief.handDealer!(snapshot, seat, unseen),
        accept: promise,
      );
    }
    final (holders, structure) = belief.predict(snapshot, seat);
    if (config.sampler == WorldSampler.sequential) {
      return (holders: holders, dealer: null, accept: promise);
    }
    final dealer = MatchedDealer(state, seat, holders);
    if (config.sampler == WorldSampler.matched || structure == null) {
      return (holders: holders, dealer: dealer, accept: promise);
    }
    final filter = StructureFilter(dealer, structure, random);
    return (
      holders: holders,
      dealer: dealer,
      accept: promise == null
          ? filter.accept
          : (deal) => promise(deal) && filter.accept(deal),
    );
  }

  /// Indices of the actions to roll out: all of them, or (above
  /// [maxActions]) the policy's move, pass, and the plays with the
  /// highest Q.
  static List<int> _candidates(
    BotAgent agent,
    GameSnapshot snapshot,
    List<TichuTurn> turns, {
    required bool canPass,
    required int chosenIndex,
    required int maxActions,
  }) {
    final count = turns.length + (canPass ? 1 : 0);
    final all = [for (var i = 0; i < count; i++) i];
    if (count <= maxActions) return all;
    final keep = <int>{chosenIndex, if (canPass) turns.length};
    final q = agent.playPolicy.pointValues(snapshot, turns, canPass: false);
    final order = [for (var i = 0; i < turns.length; i++) i]
      ..sort((a, b) => q[b].compareTo(q[a]));
    for (final i in order) {
      if (keep.length >= maxActions) break;
      keep.add(i);
    }
    return keep.toList()..sort();
  }

  /// Seed for the worlds of a decision, from what [seat] knows: their
  /// hand, the round's public record, hand sizes and the score. 30-bit
  /// arithmetic, so the web build (doubles) gives the same seed.
  static int searchSeed(GameEngineState state, int seat) {
    var h = 17;
    void mix(int x) => h = (h * 31 + x + 1) & 0x3FFFFFFF;
    final hand = [for (final c in state.hands[seat]) cardSlot(c)]..sort();
    hand.forEach(mix);
    mix(state.roundLog.length);
    for (final entry in state.roundLog) {
      mix(entry.cards.length);
      for (final c in entry.cards) {
        mix(cardSlot(c));
      }
    }
    for (var other = 0; other < 4; other++) {
      mix(other);
      mix(state.hands[other].length);
    }
    final score = state.score;
    mix(score.roundNumber);
    mix(score.teamOneTotal & 0xFFFF);
    mix(score.teamTwoTotal & 0xFFFF);
    return h;
  }

  /// Order-independent key of a set of cards.
  static String slotKey(List<Card> cards) {
    final slots = [for (final c in cards) cardSlot(c)]..sort();
    return slots.join(',');
  }

  /// The Dragon gift to play instead of [chosen] (the rule's choice of
  /// [agent]) once the first two players out were on different teams: to
  /// the opponent still holding cards ([EndgameTable.dragonGift]). Who gets
  /// the trick matters there: the last player's tricks go to the first
  /// player out.
  @override
  Future<GameAction> refineDragonGift({
    required GameEngineState state,
    required PlayerAgent agent,
    required GiveDragonAction chosen,
  }) async {
    if (agent is! BotAgent) return chosen;
    final config = agent.endgameSearch;
    if (config == null || !config.solveOneOnOne) return chosen;
    final gift = EndgameTable.dragonGift(state, agent.seat);
    if (gift == null) return chosen;
    solves++;
    if (_sameAction(gift, chosen)) return chosen;
    solveSwitches++;
    return gift;
  }

  static bool _sameAction(GameAction a, GameAction b) {
    if (a is GiveDragonAction && b is GiveDragonAction) {
      return a.targetPlayerId == b.targetPlayerId;
    }
    if (a is PassAction && b is PassAction) return true;
    if (a is PlayTurnAction && b is PlayTurnAction) {
      return slotKey(a.cards) == slotKey(b.cards) && a.inputWish == b.inputWish;
    }
    return false;
  }
}
