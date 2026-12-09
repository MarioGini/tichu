import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/services/transport/dto/session_dto.dart' as session_dto;

/// The games this device joined on other devices, kept across app restarts
/// (a phone browser reloads tabs it put away), so the player finds them in
/// the games list and goes back into their seat. Each entry's `lobbyId` is
/// the game's join code.
abstract interface class JoinedGamesStore {
  Future<List<GameLobbyListEntry>> load();

  Future<void> save(List<GameLobbyListEntry> games);
}

/// Keeps the games for this app run only.
class InMemoryJoinedGamesStore implements JoinedGamesStore {
  List<GameLobbyListEntry> _games = const [];

  @override
  Future<List<GameLobbyListEntry>> load() async => _games;

  @override
  Future<void> save(List<GameLobbyListEntry> games) async =>
      _games = List.unmodifiable(games);
}

/// Keeps the games in shared_preferences (localStorage on web).
class SharedPreferencesJoinedGamesStore implements JoinedGamesStore {
  const SharedPreferencesJoinedGamesStore();

  static const storageKey = 'peer.joinedGames';

  @override
  Future<List<GameLobbyListEntry>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(storageKey);
    if (raw == null) return const [];
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      // A corrupt entry only costs the way back into those games.
      return const [];
    }
    if (decoded is! List) return const [];
    return [
      for (final item in decoded)
        if (item is Map)
          session_dto.GameLobbyListEntryDto.fromJson(
            Map<String, dynamic>.from(item),
          ).toDomain(),
    ];
  }

  @override
  Future<void> save(List<GameLobbyListEntry> games) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      storageKey,
      jsonEncode([
        for (final game in games)
          session_dto.GameLobbyListEntryDto.fromDomain(game).toJson(),
      ]),
    );
  }
}
