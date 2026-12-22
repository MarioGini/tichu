import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/player_agent.dart';

/// A complete AI, swapped as a whole: every decision of a seat (Grand
/// Tichu, Tichu before the schupf, the schupf, plays and Tichu calls in
/// play, the Dragon gift) and whatever nets and searches make them stay
/// inside, so two AIs built on entirely different models can sit at one
/// table (a duplicate duel, or the app switching its bots).
abstract interface class TichuAi {
  /// Short name for reports (e.g. `v11`).
  String get name;

  /// A fresh player for [playerId], for one game.
  AiPlayer player(String playerId);
}

/// One seat of a [TichuAi].
abstract interface class AiPlayer {
  String get playerId;

  /// The action for [request] (every [DecisionRequest] kind; null = no
  /// action, e.g. no Tichu before the schupf), from [snapshot], what the
  /// player sees.
  ///
  /// [state] is the driver's full engine state, there for searches only:
  /// they fork it on `simulationEngine` and re-deal the cards the player
  /// cannot see. Nothing may read those cards from it otherwise.
  Future<GameAction?> decide(
    DecisionRequest request,
    GameSnapshot snapshot,
    GameEngineState state,
  );
}

/// A [TichuAi] that follows the whole table, not only its own seats' turns
/// (an external bot's bridge, `lib/headless/external_ai.dart`, keeps a copy
/// of the game): the driver tells it every deal and every action it
/// applies, and closes it when done.
abstract interface class TableObserver {
  /// A round was dealt ([state] holds the new hands).
  Future<void> roundStarted(GameEngineState state);

  /// [action] was applied to [state].
  Future<void> applied(GameEngineState state, GameAction action);

  Future<void> close();
}

/// Decision-time search a driver runs after a [PlayerAgent] chose (the
/// shared search of the headless simulator, the app's `AiTurnRunner`).
/// [EndgameSearcher] is one.
abstract interface class DecisionSearch {
  /// The play to make instead of [chosen] ([agent]'s choice in [state]);
  /// [chosen] itself when the search does not apply.
  Future<GameAction> refine({
    required GameEngineState state,
    required PlayerAgent agent,
    required GameAction chosen,
  });

  /// The Dragon gift to make instead of [chosen].
  Future<GameAction> refineDragonGift({
    required GameEngineState state,
    required PlayerAgent agent,
    required GiveDragonAction chosen,
  });
}

extension RequestSearch on DecisionSearch {
  /// The action to make instead of [chosen], [agent]'s answer to
  /// [request]: plays and Dragon gifts are searched, the rest stands.
  Future<GameAction> refineRequest(
    DecisionRequest request, {
    required GameEngineState state,
    required PlayerAgent agent,
    required GameAction chosen,
  }) async => switch (request) {
    TurnRequest() => await refine(state: state, agent: agent, chosen: chosen),
    DragonGiveRequest() when chosen is GiveDragonAction =>
      await refineDragonGift(state: state, agent: agent, chosen: chosen),
    _ => chosen,
  };
}

/// An AI made of a [BotConfig] and, when the bot has an endgame search, an
/// [EndgameSearcher] whose rollouts play `rollouts` (default: the same bot;
/// a cheaper one when the bot's play net is slow) on every seat, with
/// `belief` worlds and `value` leaves.
///
/// Its calls and schupf come from the config's nets (or heuristics) as the
/// player sees the game; its plays and Dragon gifts are then searched.
class BotAi implements TichuAi {
  @override
  final String name;
  final BotConfig bot;
  final EndgameSearcher? search;

  BotAi(
    this.name,
    this.bot, {
    BotConfig? rollouts,
    BeliefModel? belief,
    LeafEvaluator? value,
    void Function(SearchedDecision decision)? onSearched,
  }) : search = bot.endgameSearch == null
           ? null
           : EndgameSearcher(
               rolloutAgent: (playerId, _) => (rollouts ?? bot).build(playerId),
               belief: belief,
               value: value,
               onSearched: onSearched,
             );

  @override
  AiPlayer player(String playerId) => _BotAiPlayer(bot.build(playerId), search);
}

class _BotAiPlayer implements AiPlayer {
  final PlayerAgent agent;
  final EndgameSearcher? search;

  _BotAiPlayer(this.agent, this.search);

  @override
  String get playerId => agent.playerId;

  @override
  Future<GameAction?> decide(
    DecisionRequest request,
    GameSnapshot snapshot,
    GameEngineState state,
  ) async {
    final chosen = await AgentDecisions.resolve(
      request,
      agent,
      snapshot,
      state,
    );
    final search = this.search;
    if (search == null || chosen == null) return chosen;
    return search.refineRequest(
      request,
      state: state,
      agent: agent,
      chosen: chosen,
    );
  }
}
