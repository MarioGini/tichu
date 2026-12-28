import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/services/local/table_authority.dart';

Card card(CardFace face, CardColor color) => Card(face, color);

final List<PlayerSeed> playerSeeds = <PlayerSeed>[
  const PlayerSeed('Host', 0),
  const PlayerSeed('North', 1),
  const PlayerSeed('Partner', 2),
  const PlayerSeed('South', 3),
];

class PlayerSeed {
  final String displayName;
  final int seat;

  const PlayerSeed(this.displayName, this.seat);
}

/// The play phase with one card per player; any card and any pass goes.
class StaticMultiplayerEngine extends GameEngine {
  @override
  GameEngineState createGame({
    required String gameId,
    required List<GamePlayer> players,
    int targetScore = 1000,
  }) => _deal(
    super.createGame(
      gameId: gameId,
      players: players,
      targetScore: targetScore,
    ),
  );

  @override
  void startNewRound(GameEngineState state) {
    super.startNewRound(state);
    _deal(state);
  }

  static GameEngineState _deal(GameEngineState state) {
    state.phase = GamePhase.play;
    for (var seat = 0; seat < 4; seat++) {
      state.reserved[seat] = Hand.empty;
      state.hands[seat] = Hand([card(CardFace.ranks[seat], CardColor.red)]);
    }
    return state;
  }

  @override
  void applyAction(GameEngineState state, GameAction action) {
    final seat = state.seatOf(action.playerId);
    switch (action) {
      case PlayTurnAction():
        state.hands[seat] = state.hands[seat] - Hand(action.cards);
        final turn = getTurn(action.cards);
        state
          ..lastPlayedBy = seat
          ..lastPlayedTurn = turn
          ..deck = DeckState(turn, CardFace.none)
          ..currentSeat = (state.currentSeat + 1) % 4;
      case PassAction():
        state
          ..lastPlayedBy = seat
          ..lastPlayedTurn = TichuTurn.invalid
          ..currentSeat = (state.currentSeat + 1) % 4;
      default:
        break;
    }
  }
}

Future<List<GameSessionHandle>> createHumanTable(TableAuthority service) async {
  final host = await service.createLobby(
    CreateGameLobbyRequest(displayName: playerSeeds.first.displayName),
  );
  await service.claimSeat(
    host.lobbyId,
    accessToken: host.accessToken,
    seat: playerSeeds.first.seat,
  );

  final lobby = await service
      .watchLobby(host.lobbyId, accessToken: host.accessToken)
      .first;

  final handles = <GameSessionHandle>[host];
  for (final seed in playerSeeds.skip(1)) {
    final handle = await service.joinLobby(
      JoinGameLobbyRequest(
        joinCode: lobby.joinCode!,
        displayName: seed.displayName,
      ),
    );
    await service.claimSeat(
      handle.lobbyId,
      accessToken: handle.accessToken,
      seat: seed.seat,
    );
    handles.add(handle);
  }

  await service.startMatch(host.lobbyId, accessToken: host.accessToken);
  final activeLobby = await service
      .watchLobby(host.lobbyId, accessToken: host.accessToken)
      .firstWhere((snapshot) => snapshot.matchId != null);

  return [
    for (final handle in handles) handle.copyWith(matchId: activeLobby.matchId),
  ];
}
