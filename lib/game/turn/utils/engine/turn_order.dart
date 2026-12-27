import 'package:tichu/game/engine_state.dart';

void advanceToNextPlayer(GameEngineState state) {
  state.currentPlayerIndex = nextActiveIndex(state, state.currentPlayerIndex);
}

int nextActiveIndex(GameEngineState state, int startIndex) {
  final total = state.players.length;
  var next = (startIndex + 1) % total;
  if (state.finishedPlayers.isEmpty) return next;
  while (state.finishedPlayers.contains(state.players[next].id)) {
    next = (next + 1) % total;
    if (next == startIndex) {
      break;
    }
  }
  return next;
}

int partnerIndex(int index) => (index + 2) % 4;

int playerIndexById(GameEngineState state, String playerId) {
  final players = state.players;
  for (var i = 0; i < players.length; i++) {
    if (players[i].id == playerId) return i;
  }
  return -1;
}

List<String> opponentIdsForPlayer(GameEngineState state, String playerId) {
  final player = state.players.firstWhere((p) => p.id == playerId);
  return state.players
      .where((p) => p.id != playerId && (p.seat % 2 != player.seat % 2))
      .map((p) => p.id)
      .toList();
}
