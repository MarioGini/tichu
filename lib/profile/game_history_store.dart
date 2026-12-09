import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:tichu/profile/game_history.dart';

/// The games played on this device, newest first. Needs no sign-in: the
/// history belongs to the device, like the guest account.
abstract interface class GameHistoryStore {
  /// Stored games, newest first.
  Future<List<GameHistoryEntry>> load();

  /// The stored entry of game [gameId], or null.
  Future<GameHistoryEntry?> find(String gameId);

  /// Creates or replaces the entry of [entry]'s game.
  Future<void> save(GameHistoryEntry entry);

  /// Forgets every game.
  Future<void> clear();
}

/// Keeps at most [maxGames] games, dropping the oldest.
List<GameHistoryEntry> _withEntry(
  List<GameHistoryEntry> games,
  GameHistoryEntry entry,
  int maxGames,
) => [
  entry,
  ...games.where((g) => g.gameId != entry.gameId),
].take(maxGames).toList();

class InMemoryGameHistoryStore implements GameHistoryStore {
  InMemoryGameHistoryStore({this.maxGames = 200});

  final int maxGames;
  List<GameHistoryEntry> _games = [];

  @override
  Future<List<GameHistoryEntry>> load() async => List.unmodifiable(_games);

  @override
  Future<GameHistoryEntry?> find(String gameId) async =>
      _games.where((g) => g.gameId == gameId).firstOrNull;

  @override
  Future<void> save(GameHistoryEntry entry) async {
    _games = _withEntry(_games, entry, maxGames);
  }

  @override
  Future<void> clear() async => _games = [];
}

/// Keeps the history in shared_preferences (localStorage on web).
class SharedPreferencesGameHistoryStore implements GameHistoryStore {
  SharedPreferencesGameHistoryStore({this.maxGames = 200});

  static const storageKey = 'profile.gameHistory';

  final int maxGames;

  @override
  Future<List<GameHistoryEntry>> load() async {
    final prefs = await SharedPreferences.getInstance();
    return _decode(prefs.getString(storageKey));
  }

  @override
  Future<GameHistoryEntry?> find(String gameId) async =>
      (await load()).where((g) => g.gameId == gameId).firstOrNull;

  @override
  Future<void> save(GameHistoryEntry entry) async {
    final prefs = await SharedPreferences.getInstance();
    final games = _withEntry(
      _decode(prefs.getString(storageKey)),
      entry,
      maxGames,
    );
    await prefs.setString(
      storageKey,
      jsonEncode([for (final g in games) g.toJson()]),
    );
  }

  @override
  Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(storageKey);
  }

  static List<GameHistoryEntry> _decode(String? raw) {
    if (raw == null) return [];
    final List<Object?> list;
    try {
      list = jsonDecode(raw) as List<Object?>;
    } on FormatException {
      // A corrupt history starts over rather than blocking the profile.
      return [];
    }
    return [
      for (final item in list)
        GameHistoryEntry.fromJson(Map<String, Object?>.from(item! as Map)),
    ];
  }
}
