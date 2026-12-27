import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';

class TableRelationships {
  final GameSnapshot snapshot;
  final String playerId;
  final int mySeat;

  TableRelationships(this.snapshot, this.playerId)
    : mySeat = _seatOf(snapshot.players, playerId);

  // Indexed loops, no closures: every decision of a playout asks for these.

  static int _seatOf(List<GamePlayer> players, String id) {
    for (var i = 0; i < players.length; i++) {
      if (players[i].id == id) return players[i].seat;
    }
    throw StateError('No player $id.');
  }

  String? get partnerId {
    final players = snapshot.players;
    for (var i = 0; i < players.length; i++) {
      final player = players[i];
      if (player.seat % 2 == mySeat % 2 && player.id != playerId) {
        return player.id;
      }
    }
    return null;
  }

  bool isPartner(String candidateId) {
    if (candidateId == playerId) return false;
    final candidate = _playerOrNull(candidateId);
    return candidate != null && candidate.seat % 2 == mySeat % 2;
  }

  bool isOpponent(String candidateId) {
    if (candidateId == playerId) return false;
    final candidate = _playerOrNull(candidateId);
    return candidate != null && candidate.seat % 2 != mySeat % 2;
  }

  Iterable<GamePlayer> get opponents =>
      snapshot.players.where((player) => isOpponent(player.id));

  int leftSeat() => (mySeat + 1) % 4;

  int rightSeat() => (mySeat + 3) % 4;

  GamePlayer playerBySeat(int seat) {
    final players = snapshot.players;
    for (var i = 0; i < players.length; i++) {
      if (players[i].seat == seat) return players[i];
    }
    throw StateError('No player at seat $seat.');
  }

  GamePlayer? _playerOrNull(String playerId) {
    final players = snapshot.players;
    for (var i = 0; i < players.length; i++) {
      if (players[i].id == playerId) return players[i];
    }
    return null;
  }
}
