import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/legal_play_guard.dart';
import 'package:tichu/agents/smart_ai_agent.dart';
import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/player_agent.dart';
import 'package:tichu/game/simulation.dart';
import 'package:tichu/game/turn/move_generator.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// Exact solver for the one-on-one endgame.
///
/// Once two players are out and the round goes on (they were on different
/// teams), one player of each team is left. The other player's hand is
/// then exactly the set of cards the decider cannot see (everything else is
/// played or in the decider's hand), so the position is one of perfect
/// information and can be solved: a memoised minimax over every legal play,
/// pass and Dragon gift of both players, scored by the engine's own round
/// scoring (the last player's hand to the opponents, their tricks to the
/// first player out). The decider's team maximises its round points minus
/// the opponents'.
///
/// Among lines worth the same points the decider's team takes the one with
/// the fewest plays of its own (passes and the opponent's moves do not
/// count; the opponent is assumed to make it play the most): a King pair
/// then a 3 against a lone 9 leads the pair, not the Kings one by one, and
/// straights and full houses are not broken up for nothing. Internally a
/// position's score is `points * _playScale - own plays left`, so the
/// tie-break is part of the minimax and memoised positions stay exact;
/// [solve] and [values] report the points only.
///
/// The rollouts of the endgame search play these positions with the nets,
/// which can misplay even with all cards known; the solver plays them
/// perfectly. It gives up (returns null) when the search expands more than
/// [nodeBudget] positions.
///
/// The search is alpha-beta with a transposition table of bounds, moves
/// ordered by the best move of an earlier visit, then going out, then
/// longer plays first; the result is the same as a full minimax.
class OneOnOneSolver {
  /// Agents for the other decisions of the line (only the Mah Jong wish is
  /// taken from them: [SmartAiAgent.playActionFor]).
  final PlayerAgent Function(String playerId, int seat) agentFor;

  /// Distinct positions searched before giving up.
  final int nodeBudget;

  /// Reuse solved positions (off only to check the memo key in tests).
  final bool memoize;

  /// Positions kept in the memo; it is cleared before a search when larger.
  final int maxMemo;

  int nodes = 0;
  final Map<String, _Bounds> _memo = {};
  final Map<String, SmartAiAgent?> _agents = {};
  late int _team;

  OneOnOneSolver({
    required this.agentFor,
    this.nodeBudget = 20000,
    this.memoize = true,
    this.maxMemo = 100000,
  });

  /// Whether [state] is a one-on-one endgame with [playerId] to move and at
  /// most [maxCards] cards left in the two hands together.
  static bool applies(
    GameEngineState state,
    String playerId, {
    int maxCards = 28,
    bool toMove = true,
  }) {
    final active = [
      for (final p in state.players)
        if (state.hands[p.id]?.isNotEmpty ?? false) p,
    ];
    if (active.length != 2) return false;
    if (active[0].seat % 2 == active[1].seat % 2) return false;
    final cards = active.fold<int>(0, (n, p) => n + state.hands[p.id]!.length);
    if (cards > maxCards) return false;
    return !toMove || state.players[state.currentPlayerIndex].id == playerId;
  }

  /// Solved positions stay valid for the rest of the round: keep the memo
  /// while the same team decides in the same round (later decisions of the
  /// endgame are then mostly lookups).
  String? _memoOwner;

  /// The best action for [playerId] in [state] and its exact value for
  /// [playerId]'s team (round points minus the opponents'), or null when
  /// the solver does not apply or the tree is too large.
  Future<({GameAction action, int value})?> solve(
    GameEngineState state,
    String playerId,
  ) async {
    final dragon = state.pendingDragonGiveBy == playerId;
    if (!applies(state, playerId, toMove: !dragon)) return null;
    _start(state, playerId);
    try {
      final options = dragon
          ? <GameAction>[
              for (final id in state.pendingDragonGiveTargets)
                GiveDragonAction(playerId: playerId, targetPlayerId: id),
            ]
          : _ordered(state, _options(state, playerId));
      GameAction? best;
      var bestValue = _minusInfinity;
      for (final action in options) {
        final cost = _cost(action);
        final child = state.copy();
        simulationEngine.applyAction(child, _copy(action));
        // Only a value above the best so far is needed exactly.
        final v = _search(child, bestValue + cost, _plusInfinity + cost) - cost;
        if (v > bestValue) {
          bestValue = v;
          best = action;
        }
      }
      return best == null ? null : (action: best, value: _points(bestValue));
    } on _BudgetExceeded {
      return null;
    }
  }

  /// Exact values of [actions] (for [playerId] in [state]); null entries
  /// when the tree is too large. For analysis and tests.
  Future<List<int?>> values(
    GameEngineState state,
    String playerId,
    List<GameAction> actions,
  ) async {
    _start(state, playerId);
    final out = <int?>[];
    for (final action in actions) {
      nodes = 0;
      try {
        final child = state.copy();
        simulationEngine.applyAction(child, _copy(action));
        out.add(_points(_search(child, _minusInfinity, _plusInfinity)));
      } on _BudgetExceeded {
        out.add(null);
      }
    }
    return out;
  }

  void _start(GameEngineState state, String playerId) {
    _team = state.players.firstWhere((p) => p.id == playerId).seat % 2;
    nodes = 0;
    final owner =
        '${state.gameId}:${state.scoreTracker.state.roundNumber}:$_team';
    if (owner != _memoOwner || _memo.length > maxMemo) {
      _memo.clear();
      _memoOwner = owner;
    }
  }

  /// The tie-break cost of [action] for the decider's team: one per play.
  int _cost(GameAction action) => action is PlayTurnAction ? 1 : 0;

  /// Alpha-beta search with a transposition table of bounds
  /// ("alpha-beta with memory"): the exact score of [state] when it lies in
  /// (alpha, beta), else a bound on the side the window was left on.
  int _search(GameEngineState state, int alphaIn, int betaIn) {
    var alpha = alphaIn;
    var beta = betaIn;
    final score = state.scoreTracker.state;
    if (score.roundComplete) {
      final diff = score.teamOneRound - score.teamTwoRound;
      return (_team == 0 ? diff : -diff) * _playScale;
    }
    final key = memoize ? _key(state) : null;
    final entry = key == null ? null : _memo[key];
    if (entry != null) {
      if (entry.lower == entry.upper) return entry.lower;
      if (entry.lower >= beta) return entry.lower;
      if (entry.upper <= alpha) return entry.upper;
      if (entry.lower > alpha) alpha = entry.lower;
      if (entry.upper < beta) beta = entry.upper;
    }
    if (++nodes > nodeBudget) throw _BudgetExceeded();

    final request = AgentDecisions.next(simulationEngine, state);
    final List<GameAction> options;
    final String moverId;
    switch (request) {
      case TurnRequest(:final playerId):
        moverId = playerId;
        options = _options(state, playerId);
      case DragonGiveRequest(:final playerId, :final opponentIds):
        moverId = playerId;
        options = [
          for (final id in opponentIds)
            GiveDragonAction(playerId: playerId, targetPlayerId: id),
        ];
      case SchupfReceiptRequest(:final playerId):
        final child = state.copy();
        simulationEngine.applyAction(
          child,
          AcknowledgeSchupfAction(playerId: playerId),
        );
        return _search(child, alpha, beta);
      default:
        throw StateError('No play decision in a one-on-one endgame: $request');
    }
    if (options.isEmpty) {
      throw StateError('No legal action for $moverId');
    }
    final mover = state.players.firstWhere((p) => p.id == moverId);
    final maximise = mover.seat % 2 == _team;

    // The best move of an earlier search of this position first, then
    // the heuristic order.
    final order = [for (var i = 0; i < options.length; i++) i];
    order.sort((a, b) => _rank(state, options[a]) - _rank(state, options[b]));
    final hint = entry?.best ?? -1;
    if (hint >= 0 && hint < options.length) {
      order
        ..remove(hint)
        ..insert(0, hint);
    }

    var a = alpha;
    var b = beta;
    var g = maximise ? _minusInfinity : _plusInfinity;
    var bestIndex = order.first;
    for (final i in order) {
      final action = options[i];
      final cost = maximise ? _cost(action) : 0;
      final child = state.copy();
      simulationEngine.applyAction(child, _copy(action));
      final v = _search(child, a + cost, b + cost) - cost;
      if (maximise) {
        if (v > g) {
          g = v;
          bestIndex = i;
        }
        if (g > a) a = g;
      } else {
        if (v < g) {
          g = v;
          bestIndex = i;
        }
        if (g < b) b = g;
      }
      if (a >= b) break;
    }
    if (key != null) {
      final e = entry ?? (_memo[key] = _Bounds());
      if (g <= alpha) {
        e.upper = g;
      } else if (g >= beta) {
        e.lower = g;
      } else {
        e
          ..lower = g
          ..upper = g;
      }
      e.best = bestIndex;
    }
    return g;
  }

  /// Search order of [action] (lower first): plays that go out, then
  /// longer plays, then the pass.
  static int _rank(GameEngineState state, GameAction action) {
    if (action is! PlayTurnAction) return 100;
    final left =
        (state.hands[action.playerId]?.length ?? 0) - action.cards.length;
    return left == 0 ? 0 : 20 - action.cards.length;
  }

  /// [options] in search order.
  List<GameAction> _ordered(GameEngineState state, List<GameAction> options) =>
      [...options]..sort((a, b) => _rank(state, a) - _rank(state, b));

  /// Every legal play (wish-filtered) and the pass when legal. The Mah
  /// Jong's wish is the agent's ([SmartAiAgent.playActionFor]).
  List<GameAction> _options(GameEngineState state, String playerId) {
    final hand = List<Card>.from(state.hands[playerId] ?? const <Card>[]);
    final deck = state.deck;
    final turns = LegalPlayGuard.filterMoveGeneratorTurns(
      deck: deck,
      hand: hand,
      moveGeneratorTurns: generateLegalTurns(deck, hand),
    );
    GameSnapshot? snapshot;
    final out = <GameAction>[];
    for (final t in turns) {
      final agent = t.cards.any((c) => c.face == CardFace.mahJong)
          ? _agentFor(state, playerId)
          : null;
      out.add(
        agent == null
            ? PlayTurnAction(playerId: playerId, cards: t.cards)
            : agent.playActionFor(
                snapshot ??= simulationEngine.buildSnapshot(state),
                t,
              ),
      );
    }
    if (LegalPlayGuard.canPass(deck: deck, hand: hand)) {
      out.add(PassAction(playerId: playerId));
    }
    return out;
  }

  SmartAiAgent? _agentFor(GameEngineState state, String playerId) =>
      _agents.putIfAbsent(playerId, () {
        final seat = state.players.firstWhere((p) => p.id == playerId).seat;
        final a = agentFor(playerId, seat);
        return a is SmartAiAgent ? a : null;
      });

  String _key(GameEngineState s) {
    final b = StringBuffer()
      ..write(s.currentPlayerIndex)
      ..write('|')
      ..write(s.phase.index)
      ..write('|');
    for (final p in s.players) {
      final slots = [
        for (final c in s.hands[p.id] ?? const <Card>[]) cardSlot(c),
      ]..sort();
      b
        ..write(slots.join(','))
        ..write(';')
        ..write(s.scoreTracker.state.playerRoundPoints[p.id] ?? 0)
        ..write('/');
    }
    final deck = s.deck;
    final trick = [for (final c in deck.turn.cards) cardSlot(c)]..sort();
    final pile = [for (final c in s.currentTrickCards) cardSlot(c)]..sort();
    b
      ..write('|${deck.turn.type.index}:${trick.join(',')}')
      ..write('|${deck.wish.index}|${deck.currentWinner}')
      ..write('|${s.consecutivePasses}|${pile.join(',')}')
      ..write('|${s.lastPlayedBy}|${s.lastPlayedTurn?.type.index}')
      ..write(
        ':${[for (final c in s.lastPlayedTurn?.cards ?? const <Card>[]) cardSlot(c)].join(',')}',
      )
      ..write(
        '|${s.pendingDragonGiveBy}|${s.pendingDragonGiveTargets.join(',')}',
      )
      ..write('|${s.finishedPlayers.join(',')}')
      ..write('|${s.scoreTracker.state.finishOrder.join(',')}');
    return b.toString();
  }

  static GameAction _copy(GameAction action) => action is PlayTurnAction
      ? PlayTurnAction(
          playerId: action.playerId,
          cards: List<Card>.from(action.cards),
          inputWish: action.inputWish,
        )
      : action;
}

class _BudgetExceeded implements Exception {}

/// What a search found about a position: its score lies in
/// [lower]..[upper] (equal when exact); [best] is the index of the best
/// option found, searched first next time.
class _Bounds {
  int lower = _minusInfinity;
  int upper = _plusInfinity;
  int best = -1;
}

/// Points scale of the internal score: the decider's plays left (at most
/// one per card, 14) stay far below it.
const int _playScale = 1024;

/// The points of an internal score `points * _playScale - plays`.
int _points(int score) => (score / _playScale).round();

/// Bounds of the minimax values. Literals, not `-1 << 30`: dart2js makes
/// shift results unsigned 32-bit, so `-1 << 30` was +3221225472 on the web
/// and the maximiser never found a move (the solver returned nothing).
const int _minusInfinity = -1073741824;
const int _plusInfinity = 1073741824;
