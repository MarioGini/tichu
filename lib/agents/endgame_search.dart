import 'dart:math';

import 'package:tichu/agents/bot_agent.dart';
import 'package:tichu/agents/bot_turn_rules.dart';
import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/endgame_table.dart';
import 'package:tichu/agents/halving_search.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/agents/matched_dealer.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/agents/partner_convention.dart';
import 'package:tichu/agents/tichu_ai.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/player_agent.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/simulation.dart';
import 'package:tichu/game/turn/tichu_data.dart';

export 'package:tichu/agents/matched_dealer.dart'
    show Deal, MatchedDealer, StructureFilter, UnseenCards, WorldSampler;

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
  /// v10's), matched to its marginals ([MatchedDealer]), or matched and
  /// filtered by the net's structure heads ([StructureFilter]; the app's,
  /// `ShippedBots.valueSearch`).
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

  /// Worlds the Tichu decision plays out, with the call and without it
  /// (0 = off: the bot's call strategy decides alone).
  final int callWorlds;

  /// The searched Tichu decision calls when the call's mean advantage
  /// (round points), plus [callLogitWeight] times the call actor's logit,
  /// plus [callBias], is positive. The playouts overrate the call, hence
  /// a negative bias.
  final double callLogitWeight;
  final double callBias;

  /// The searching team's partner-passing convention: worlds must keep the
  /// partner's high-card promise ([conventionAccept]).
  final PartnerConvention partnerConvention;

  const EndgameSearch({
    this.callWorlds = 0,
    this.callLogitWeight = 0,
    this.callBias = 0,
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
    int? callWorlds,
    double? callLogitWeight,
    double? callBias,
  }) => EndgameSearch(
    callWorlds: callWorlds ?? this.callWorlds,
    callLogitWeight: callLogitWeight ?? this.callLogitWeight,
    callBias: callBias ?? this.callBias,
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

/// The other players' hands with the cards [actorId] cannot see in [state]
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
  String actorId,
  Random random, {
  List<List<double>>? holders,
  MatchedDealer? dealer,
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
      deal = dealUnseen(
        state,
        actorId,
        random,
        holders: holders,
        dealer: dealer,
      );
      if (accept(deal)) return deal;
    }
    return deal;
  }
  if (dealer != null) return dealer.deal(random);
  final unseen = UnseenCards.of(state, actorId);
  final others = unseen.others;
  final pinned = unseen.pinned;
  final pool = unseen.pool..shuffle(random);
  if (holders != null) {
    final room = {...unseen.room};
    final rel = unseen.relative;
    final dealt = <String, List<Card>>{
      for (final id in others) id: [...?pinned[id]],
    };
    for (final card in pool) {
      final slot = cardSlot(card);
      var total = 0.0;
      final w = <String, double>{};
      for (final id in others) {
        final r = room[id]!;
        if (r <= 0) continue;
        final p = slot >= 0 ? holders[slot][rel[id]!] : 1.0;
        // Room in the hand keeps the deal feasible; the belief tilts it.
        w[id] = (p + 1e-3) * r;
        total += w[id]!;
      }
      var x = random.nextDouble() * total;
      var pick = w.keys.last;
      for (final e in w.entries) {
        x -= e.value;
        if (x <= 0) {
          pick = e.key;
          break;
        }
      }
      dealt[pick]!.add(card);
      room[pick] = room[pick]! - 1;
    }
    return dealt;
  }
  var next = 0;
  final result = <String, List<Card>>{};
  for (final id in others) {
    final size = state.hands[id]!.length;
    final keep = pinned[id] ?? const <Card>[];
    final hand = [...keep];
    while (hand.length < size) {
      hand.add(pool[next++]);
    }
    result[id] = hand;
  }
  return result;
}

/// The deals that keep the partner's high-card promise under [convention]
/// (null when there is none to keep): the partner's high cards after the
/// schupf, i.e. those in their hand in the deal and those they played this
/// round, minus the ones [actorId] passed them, must match what the card
/// they passed [actorId] promised.
///
/// High cards the opponents passed the partner are unknown and counted as
/// the partner's own. When the cards the partner already played break an
/// upper bound (an opponent must have passed them a high card), the promise
/// cannot be read any more and there is no filter. Neither is there for a
/// human partner: people do not know the bots' convention, so their pass
/// promises nothing.
bool Function(Deal deal)? conventionAccept(
  GameEngineState state,
  String actorId,
  PartnerConvention convention,
) {
  if (convention == PartnerConvention.none) return null;
  final actor = state.players.firstWhere((p) => p.id == actorId);
  final partner = state.players.firstWhere(
    (p) => p.seat == (actor.seat + 2) % 4,
  );
  if (partner.type != PlayerType.automated) return null;
  final calls = state.scoreTracker.state.tichuCalls;
  if (!convention.appliesTo(
    calls[partner.id] ?? TichuCall.none,
    calls[actorId] ?? TichuCall.none,
  )) {
    return null;
  }
  final received = state.completedSchupfSelections[partner.id]?.toPartner;
  if (received == null) return null;
  final promise = convention.promise(received);
  final played = PartnerConvention.highCards([
    for (final e in state.roundLog)
      if (e.playerId == partner.id) ...e.cards,
  ]);
  final given = state.completedSchupfSelections[actorId]?.toPartner;
  final gift = given != null && PartnerConvention.isHighCard(given) ? 1 : 0;
  if (!PartnerConvention.keepsSoFar(promise, played - gift)) return null;
  return (deal) => PartnerConvention.keeps(
    promise,
    PartnerConvention.highCards(deal[partner.id] ?? const <Card>[]) +
        played -
        gift,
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

  Future<List<List<(double, double)?>>> rollOut(
    GameEngineState base,
    List<Deal> deals,
    Map<int, GameAction> actions,
    int count, {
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
  /// Fresh agents for the rollouts, by player id and seat.
  final PlayerAgent Function(String playerId, int seat) rolloutAgent;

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

  /// Called with every decision the halving search makes (training rows
  /// for a play net, `rl/play/play_train.py`).
  final void Function(SearchedDecision decision)? onSearched;

  EndgameSearcher({
    required this.rolloutAgent,
    this.yieldBetweenRollouts = false,
    this.belief,
    this.workers,
    this.value,
    this.onSearched,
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
    if (config.callWorlds > 0 &&
        chosen.playerId == agent.playerId &&
        (chosen is CallTichuAction || chosen is PlayTurnAction)) {
      final decided = await _refineCall(state, agent, config, chosen);
      if (decided is CallTichuAction) return decided;
      return _refinePlay(state: state, agent: agent, chosen: decided);
    }
    return _refinePlay(state: state, agent: agent, chosen: chosen);
  }

  /// The Tichu call, or the play to make without it: [chosen] is the call
  /// strategy's answer (the call, or the play it makes instead).
  Future<GameAction> _refineCall(
    GameEngineState state,
    BotAgent agent,
    EndgameSearch config,
    GameAction chosen,
  ) async {
    final snapshot = simulationEngine.buildSnapshot(state);
    if (!agent.mayCallTichu(snapshot)) return chosen;
    final play = chosen is CallTichuAction
        ? await agent.selectTurn(snapshot)
        : chosen;
    final advantages = await callAdvantages(
      state: state,
      playerId: agent.playerId,
      config: config,
      play: play,
    );
    if (advantages.isEmpty) return chosen;
    final mean = advantages.reduce((a, b) => a + b) / advantages.length;
    final score =
        mean +
        config.callLogitWeight * (agent.tichuLogit(snapshot) ?? 0) +
        config.callBias;
    return score > 0 ? CallTichuAction(playerId: agent.playerId) : play;
  }

  /// What calling Tichu gains [playerId]'s team over making [play] without
  /// a call, in round points: one value per world of
  /// [EndgameSearch.callWorlds], both played out to the end of the round.
  Future<List<double>> callAdvantages({
    required GameEngineState state,
    required String playerId,
    required EndgameSearch config,
    required GameAction play,
  }) async {
    final random = Random(searchSeed(state, playerId));
    final (:holders, :dealer, :accept) = _dealing(
      state,
      simulationEngine.buildSnapshot(state),
      playerId,
      config,
      random,
    );
    final points = await _rollOutWorlds(
      state,
      [
        for (var w = 0; w < config.callWorlds; w++)
          dealUnseen(
            state,
            playerId,
            random,
            holders: holders,
            dealer: dealer,
            accept: accept,
          ),
      ],
      {0: CallTichuAction(playerId: playerId), 1: play},
      2,
    );
    rollouts += 2 * config.callWorlds;
    final team = state.players.firstWhere((p) => p.id == playerId).seat % 2;
    return [
      for (final lead in teamLeads(points, team))
        if ((lead[0], lead[1]) case (final call?, final none?)) call - none,
    ];
  }

  /// What calling Grand Tichu gains [playerId]'s team, in round points: one
  /// value per world of [worlds]. The other hands and the cards still to be
  /// dealt are unknown, so they are dealt uniformly.
  Future<List<double>> grandAdvantages({
    required GameEngineState state,
    required String playerId,
    required int worlds,
  }) async {
    final random = Random(searchSeed(state, playerId));
    final points = await _rollOutWorlds(
      state,
      [
        for (var w = 0; w < worlds; w++)
          dealBeforeGrand(state, playerId, random),
      ],
      {
        0: GrandTichuDecisionAction(playerId: playerId, call: true),
        1: GrandTichuDecisionAction(playerId: playerId, call: false),
      },
      2,
    );
    rollouts += 2 * worlds;
    final team = state.players.firstWhere((p) => p.id == playerId).seat % 2;
    return [
      for (final lead in teamLeads(points, team))
        if ((lead[0], lead[1]) case (final call?, final none?)) call - none,
    ];
  }

  /// A deal of the Grand Tichu phase: every player's whole hand, the cards
  /// held now first and those still to be dealt after them ([applyDeal]).
  /// [actorId] keeps the cards it holds.
  static Deal dealBeforeGrand(
    GameEngineState state,
    String actorId,
    Random random,
  ) {
    final held = state.hands[actorId]!;
    final pool = [
      for (final p in state.players) ...[
        if (p.id != actorId) ...state.hands[p.id]!,
        ...state.reservedHands[p.id]!,
      ],
    ]..sort((a, b) => cardSlot(a).compareTo(cardSlot(b)));
    pool.shuffle(random);
    var next = 0;
    List<Card> draw(int n) => pool.sublist(next, next += n);
    return {
      for (final p in state.players)
        p.id: [
          if (p.id == actorId) ...held else ...draw(state.hands[p.id]!.length),
          ...draw(state.reservedHands[p.id]!.length),
        ],
    };
  }

  /// Gives the players of [world] the hands of [deal]. In the Grand Tichu
  /// phase a hand also holds the cards still to be dealt
  /// ([dealBeforeGrand]).
  static void applyDeal(GameEngineState world, Deal deal) {
    deal.forEach((id, hand) {
      if (world.phase == GamePhase.grandTichu) {
        final now = world.hands[id]!.length;
        world.hands[id] = hand.sublist(0, now);
        world.reservedHands[id] = hand.sublist(now);
      } else {
        world.hands[id] = hand;
      }
    });
  }

  /// [refine] for a play or a pass.
  Future<GameAction> _refinePlay({
    required GameEngineState state,
    required BotAgent agent,
    required GameAction chosen,
  }) async {
    final config = agent.endgameSearch;
    if (config == null) return chosen;
    if (chosen is! PlayTurnAction && chosen is! PassAction) return chosen;
    final playerId = agent.playerId;
    if (chosen.playerId != playerId) return chosen;
    final current = state.players[state.currentPlayerIndex];
    if (current.id != playerId) return chosen;
    final maxSolve = min(config.solveMaxCards, 23);
    if (config.solveOneOnOne &&
        EndgameTable.applies(state, playerId, maxCards: maxSolve)) {
      stopwatch.start();
      try {
        // Among the best actions the policy's own, else the longest play.
        final solved = EndgameTable(
          maxCards: maxSolve,
          nodeBudget: config.solveBudget,
        ).best(state, playerId, prefer: (a) => _sameAction(a, chosen));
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
    final hand = state.hands[playerId] ?? const <Card>[];
    if (hand.isEmpty || hand.length > config.maxCards) return chosen;

    final snapshot = simulationEngine.buildSnapshot(state);
    final options = searchableActions(snapshot, playerId);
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
    final playerId = agent.playerId;
    final team = state.players[state.currentPlayerIndex].seat % 2;
    final actions = [
      for (final i in indices)
        if (i == chosenIndex)
          chosen
        else if (i >= turns.length)
          PassAction(playerId: playerId)
        else
          agent.playActionFor(snapshot, turns[i]),
    ];
    final q = agent.playPolicy.pointValues(snapshot, turns, canPass: canPass);
    final random = Random(searchSeed(state, playerId));
    final (:holders, :dealer, :accept) = _dealing(
      state,
      snapshot,
      playerId,
      config,
      random,
    );
    final deals = <Deal>[];
    final value = this.value;
    final leafAfter = config.leafAfter;
    if (leafAfter != null && value == null) {
      throw StateError('leafAfter needs a value net');
    }

    /// Round points (team one, team two) as this team's lead.
    double valueOf((double, double) points) =>
        team == 0 ? points.$1 - points.$2 : points.$2 - points.$1;

    Future<List<List<double?>>> evaluate(
      List<int> worlds,
      List<int> which,
    ) async {
      final last = worlds.isEmpty ? -1 : worlds.reduce(max);
      while (deals.length <= last) {
        deals.add(
          dealUnseen(
            state,
            playerId,
            random,
            holders: holders,
            dealer: dealer,
            accept: accept,
          ),
        );
      }
      rollouts += worlds.length * which.length;
      final points = await _rollOutWorlds(
        state,
        [for (final w in worlds) deals[w]],
        {for (final k in which) k: actions[k]},
        actions.length,
        leafAfter: leafAfter,
      );
      return [
        for (final row in points)
          [
            for (final k in which)
              if (row[k] case final p?) valueOf(p) else null,
          ],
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
    onSearched?.call(
      SearchedDecision(
        snapshot: snapshot,
        playerId: playerId,
        turns: [
          for (final i in indices)
            if (i < turns.length) turns[i] else null,
        ],
        holders: holders,
        result: result,
      ),
    );
    if (result.pick == indices.indexOf(chosenIndex)) return chosen;
    switches++;
    return actions[result.pick];
  }

  /// [rollOutWorlds] here or, with [workers], split over them.
  Future<List<List<(double, double)?>>> _rollOutWorlds(
    GameEngineState base,
    List<Deal> deals,
    Map<int, GameAction> actions,
    int count, {
    int? leafAfter,
  }) async {
    final pool = workers;
    if (pool == null || pool.size < 2 || deals.length < 2) {
      return rollOutWorlds(
        base,
        deals,
        actions,
        count,
        rolloutAgent,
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
          count,
          leafAfter: leafAfter,
        ),
    ]);
    return [
      for (var w = 0; w < deals.length; w++) results[w % batches][w ~/ batches],
    ];
  }

  /// [rollOutWorlds]' round points as [team]'s lead (its points minus
  /// the other team's).
  static List<List<double?>> teamLeads(
    List<List<(double, double)?>> points,
    int team,
  ) => [
    for (final row in points)
      [
        for (final p in row)
          if (p == null) null else if (team == 0) p.$1 - p.$2 else p.$2 - p.$1,
      ],
  ];

  /// Plays each of [actions] (by action index) out in [base] with each of
  /// [deals] (the other players' hands) with fresh bots from [agentFor]:
  /// `points[world][action]`, the round points (team one, team two), null
  /// where not rolled out or stuck. With [leafAfter], a rollout stops at
  /// the first turn after that many actions and [value] estimates the
  /// round from there (all leaves in one batch).
  static Future<List<List<(double, double)?>>> rollOutWorlds(
    GameEngineState base,
    List<Deal> deals,
    Map<int, GameAction> actions,
    int count,
    PlayerAgent Function(String playerId, int seat) agentFor, {
    int? leafAfter,
    LeafEvaluator? value,
    bool yieldBetweenRollouts = false,
  }) async {
    if (leafAfter != null && value == null) {
      throw ArgumentError.value(value, 'value', 'leafAfter needs a value net');
    }
    final points = [
      for (final _ in deals) List<(double, double)?>.filled(count, null),
    ];
    final leaves = <(int, int, GameEngineState, String)>[];
    for (final (w, deal) in deals.indexed) {
      final world = base.copy();
      applyDeal(world, deal);
      for (final MapEntry(key: k, value: action) in actions.entries) {
        final fork = world.copy();
        final agents = {
          for (final p in fork.players) p.id: agentFor(p.id, p.seat),
        };
        simulationEngine.applyAction(fork, _copyAction(action));
        final playout = await playOutToLeaf(fork, agents, leafAfter: leafAfter);
        if (yieldBetweenRollouts) await Future<void>.delayed(Duration.zero);
        switch (playout) {
          case null:
            break;
          case PlayoutEnd(:final teamOne, :final teamTwo):
            points[w][k] = (teamOne, teamTwo);
          case PlayoutLeaf(:final playerId):
            leaves.add((w, k, fork, playerId));
        }
      }
    }
    if (leaves.isNotEmpty) {
      final estimates = value!.roundPointsAll([
        for (final (_, _, fork, id) in leaves)
          (simulationEngine.buildSnapshot(fork), id),
      ]);
      for (final (i, (w, k, fork, id)) in leaves.indexed) {
        final (us, them) = estimates[i];
        final seat = fork.players.firstWhere((p) => p.id == id).seat;
        points[w][k] = seat.isEven ? (us, them) : (them, us);
      }
    }
    return points;
  }

  /// How a decision deals its worlds: the belief's holder probabilities
  /// (null: uniformly), the [MatchedDealer] for [EndgameSearch.sampler]
  /// (null: card by card), and the test a deal must pass: the partner's
  /// promise ([conventionAccept]) and, for [WorldSampler.structured], the
  /// belief's structure heads ([StructureFilter], seeded from [random]).
  ({
    List<List<double>>? holders,
    MatchedDealer? dealer,
    bool Function(Deal deal)? accept,
  })
  _dealing(
    GameEngineState state,
    GameSnapshot snapshot,
    String playerId,
    EndgameSearch config,
    Random random,
  ) {
    final promise = conventionAccept(state, playerId, config.partnerConvention);
    final belief = this.belief;
    if (!config.beliefWorlds || belief == null) {
      return (holders: null, dealer: null, accept: promise);
    }
    final (holders, structure) = belief.predict(snapshot, playerId);
    if (config.sampler == WorldSampler.sequential) {
      return (holders: holders, dealer: null, accept: promise);
    }
    final dealer = MatchedDealer(state, playerId, holders);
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

  /// Seed for the worlds of a decision, from what [actorId] knows: their
  /// hand, the round's public record, hand sizes and the score. 30-bit
  /// arithmetic, so the web build (doubles) gives the same seed.
  static int searchSeed(GameEngineState state, String actorId) {
    var h = 17;
    void mix(int x) => h = (h * 31 + x + 1) & 0x3FFFFFFF;
    final hand = [
      for (final c in state.hands[actorId] ?? const <Card>[]) cardSlot(c),
    ]..sort();
    hand.forEach(mix);
    mix(state.roundLog.length);
    for (final entry in state.roundLog) {
      mix(entry.cards.length);
      for (final c in entry.cards) {
        mix(cardSlot(c));
      }
    }
    for (final p in state.players) {
      mix(p.seat);
      mix(state.hands[p.id]?.length ?? 0);
    }
    final score = state.scoreTracker.state;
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
    final gift = EndgameTable.dragonGift(state, agent.playerId);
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

  static GameAction _copyAction(GameAction action) => action is PlayTurnAction
      ? PlayTurnAction(
          playerId: action.playerId,
          cards: List<Card>.from(action.cards),
          inputWish: action.inputWish,
        )
      : action;
}

/// A decision of the halving search: the candidates and what the search
/// found for each.
class SearchedDecision {
  /// What the player saw.
  final GameSnapshot snapshot;
  final String playerId;

  /// The candidates (null = the pass), in the order of [result]'s lists.
  final List<TichuTurn?> turns;

  /// The belief net's `p[slot][k]` the worlds were dealt from (null: the
  /// search dealt uniformly).
  final List<List<double>>? holders;

  /// The pick, each candidate's mean value (points) and worlds.
  final HalvingResult result;

  const SearchedDecision({
    required this.snapshot,
    required this.playerId,
    required this.turns,
    required this.holders,
    required this.result,
  });
}
