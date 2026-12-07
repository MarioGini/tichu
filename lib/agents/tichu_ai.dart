import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/player_agent.dart';

/// A complete AI, swapped as a whole: whatever nets and search it uses stay
/// inside, so two AIs built on entirely different models can sit at one
/// table (a duplicate duel, or the app switching its bots).
///
/// Its [agent]s decide everything from what a player sees (calls, schupf,
/// plays, the Dragon); its [search], if any, may then change a play or a
/// Dragon gift. The search gets the driver's engine state and must only
/// simulate on forks of it (`simulationEngine`).
abstract interface class TichuAi {
  /// Short name for reports (e.g. `v10`).
  String get name;

  /// A fresh agent for [playerId], for one game.
  PlayerAgent agent(String playerId);

  /// Decision-time search over the agents' choices; null = none.
  DecisionSearch? get search;
}

/// Decision-time search a driver runs after the agent chose (the headless
/// simulator, the app's `AiTurnRunner`). [EndgameSearcher] is one.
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

/// An AI made of a [BotConfig] (its nets and heuristics) and, when the bot
/// has an endgame search, an [EndgameSearcher] whose rollouts play the same
/// bot on every seat, with `belief` worlds and `value` leaves.
class BotAi implements TichuAi {
  @override
  final String name;
  final BotConfig bot;

  @override
  final EndgameSearcher? search;

  BotAi(this.name, this.bot, {BeliefModel? belief, LeafEvaluator? value})
    : search = bot.endgameSearch == null
          ? null
          : EndgameSearcher(
              rolloutAgent: (playerId, _) => bot.build(playerId),
              belief: belief,
              value: value,
            );

  @override
  PlayerAgent agent(String playerId) => bot.build(playerId);
}
