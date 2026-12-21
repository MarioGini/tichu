import 'package:tichu/agents/table_relationships.dart';
import 'package:tichu/agents/tichu_ai.dart';
import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/headless/external_ai.dart';

/// The kinds of decisions a [HybridAi] can hand to its other bot.
enum HybridPart {
  /// The exchange.
  schupf,

  /// The Grand Tichu question.
  grand,

  /// The Tichu question before a play.
  tichu,

  /// Plays and Dragon gifts after a call of the seat's own team.
  ours,

  /// Those after a call of the opponents alone.
  theirs,

  /// Those with no call on the table.
  quiet;

  /// The play part [snapshot] belongs to, for [playerId].
  static HybridPart ofPlay(GameSnapshot snapshot, String playerId) {
    final calls = snapshot.scoreState.tichuCalls;
    bool called(String? id) => (calls[id] ?? TichuCall.none) != TichuCall.none;
    final partner = TableRelationships(snapshot, playerId).partnerId;
    if (called(playerId) || called(partner)) return ours;
    return calls.values.any((c) => c != TichuCall.none) ? theirs : quiet;
  }
}

/// [bot] with the decisions in [parts] made by [external] instead: a
/// diagnosis tool that prices each part of a bot in points per match.
///
/// With [HybridPart.tichu] the caller must give a [bot] that never calls
/// Tichu itself.
class HybridAi implements TichuAi, TableObserver {
  @override
  final String name;
  final TichuAi bot;
  final ExternalAi external;
  final Set<HybridPart> parts;

  HybridAi(this.name, this.bot, this.external, this.parts);

  @override
  AiPlayer player(String playerId) => _HybridPlayer(
    bot.player(playerId),
    external.externalPlayer(playerId),
    parts,
  );

  @override
  Future<void> roundStarted(GameEngineState state) =>
      external.roundStarted(state);

  @override
  Future<void> applied(GameEngineState state, GameAction action) =>
      external.applied(state, action);

  @override
  Future<void> close() => external.close();
}

class _HybridPlayer implements AiPlayer {
  final AiPlayer bot;
  final ExternalPlayer external;
  final Set<HybridPart> parts;

  _HybridPlayer(this.bot, this.external, this.parts);

  @override
  String get playerId => bot.playerId;

  @override
  Future<GameAction?> decide(
    DecisionRequest request,
    GameSnapshot snapshot,
    GameEngineState state,
  ) async {
    switch (request) {
      case SchupfRequest() when parts.contains(HybridPart.schupf):
      case GrandTichuRequest() when parts.contains(HybridPart.grand):
        return external.decide(request, snapshot, state);
      case DragonGiveRequest()
          when parts.contains(HybridPart.ofPlay(snapshot, playerId)):
        return external.decide(request, snapshot, state);
      case TurnRequest():
        if (parts.contains(HybridPart.tichu) &&
            await external.callsTichu(snapshot, state)) {
          return CallTichuAction(playerId: playerId);
        }
        if (!parts.contains(HybridPart.ofPlay(snapshot, playerId))) {
          return bot.decide(request, snapshot, state);
        }
        // The bot answers its own Tichu question with its play.
        if (!parts.contains(HybridPart.tichu) &&
            (snapshot.canCallTichuByPlayer[playerId] ?? false)) {
          final own = await bot.decide(request, snapshot, state);
          if (own is CallTichuAction) return own;
        }
        return external.play(snapshot, state);
      case _:
        return bot.decide(request, snapshot, state);
    }
  }
}
