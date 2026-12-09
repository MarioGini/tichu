import 'package:tichu/game/game_session.dart';

/// Messages between devices for peer-hosted games: every device has an
/// inbox that only it reads and every device may send to.
///
/// The player who creates a game runs it on their device (the host); the
/// other players send it requests and it answers and pushes their views
/// into their inboxes. See `doc/multiplayer.md`.
abstract interface class PeerNetwork {
  /// This device's address (its Supabase auth user id).
  String get selfId;

  /// Messages sent to [selfId]; a broadcast stream.
  Stream<Map<String, dynamic>> get inbox;

  /// Completes once [inbox] receives, so an answer to a request sent
  /// after it is not missed.
  Future<void> get ready;

  /// Sends [message] to the inbox of [peerId]. The network sets its
  /// `from` to [selfId], so the receiver knows who sent it: a sender
  /// cannot pass itself off as another device.
  Future<void> send(String peerId, Map<String, dynamic> message);
}

/// Where hosts publish their games: the public ones are listed, and every
/// join code leads to its host.
abstract interface class GameDirectory {
  /// Registers or refreshes the game [joinCode] hosted by this device.
  /// False when another device's live game has that code.
  Future<bool> host(
    String joinCode, {
    required bool listed,
    required GameLobbyListEntry listing,
  });

  /// Removes the game [joinCode] of this device.
  Future<void> unhost(String joinCode);

  /// The device hosting [joinCode], or null when no live game has it.
  Future<String?> findHost(String joinCode);

  /// The listed games and their hosts; each game's `lobbyId` is its join
  /// code.
  Future<List<ListedGame>> listedGames();
}

/// A game of the [GameDirectory] list and the device hosting it.
typedef ListedGame = ({String hostId, GameLobbyListEntry game});

/// The host of a game did not answer: it closed the app or lost its
/// connection.
class HostUnreachableException implements Exception {
  const HostUnreachableException();

  @override
  String toString() => 'The host of this game is not answering.';
}
