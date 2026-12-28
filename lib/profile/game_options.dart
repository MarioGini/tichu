import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tichu/agents/bot_schupf.dart';
import 'package:tichu/profile/auto_pass.dart';

/// The player's in-game options, set in the game's options dialog and kept
/// on the device for the next game.
@immutable
class GameOptions {
  const GameOptions({
    this.opponentDelaySeconds = 1.0,
    this.autoPassMode = AutoPassMode.on,
    this.soundEnabled = true,
    this.aiSuggestionEnabled = true,
    this.botSchupf = BotSchupf.learned,
  });

  factory GameOptions.fromJson(Map<String, Object?> json) {
    const defaults = GameOptions();
    final autoPass = json['autoPassMode'];
    final botSchupf = json[_botSchupfKey];
    return GameOptions(
      opponentDelaySeconds:
          (json['opponentDelaySeconds'] as num?)?.toDouble() ??
          defaults.opponentDelaySeconds,
      autoPassMode:
          AutoPassMode.values.where((m) => m.name == autoPass).firstOrNull ??
          defaults.autoPassMode,
      soundEnabled: json['soundEnabled'] as bool? ?? defaults.soundEnabled,
      aiSuggestionEnabled:
          json['aiSuggestionEnabled'] as bool? ?? defaults.aiSuggestionEnabled,
      botSchupf:
          BotSchupf.values.where((s) => s.name == botSchupf).firstOrNull ??
          defaults.botSchupf,
    );
  }

  /// Not `botSchupf`, its key before [BotSchupf.learned]: every saved game
  /// option wrote the old default there, which would keep the weaker schupf.
  static const _botSchupfKey = 'schupf';

  /// How long a bot's move stays on the table before the next one.
  final double opponentDelaySeconds;
  final AutoPassMode autoPassMode;
  final bool soundEnabled;

  /// Whether the bot's suggested move is preselected in the hand.
  final bool aiSuggestionEnabled;

  /// How the bots pass at the schupf (from the next round on).
  final BotSchupf botSchupf;

  GameOptions copyWith({
    double? opponentDelaySeconds,
    AutoPassMode? autoPassMode,
    bool? soundEnabled,
    bool? aiSuggestionEnabled,
    BotSchupf? botSchupf,
  }) => GameOptions(
    opponentDelaySeconds: opponentDelaySeconds ?? this.opponentDelaySeconds,
    autoPassMode: autoPassMode ?? this.autoPassMode,
    soundEnabled: soundEnabled ?? this.soundEnabled,
    aiSuggestionEnabled: aiSuggestionEnabled ?? this.aiSuggestionEnabled,
    botSchupf: botSchupf ?? this.botSchupf,
  );

  Map<String, Object?> toJson() => {
    'opponentDelaySeconds': opponentDelaySeconds,
    'autoPassMode': autoPassMode.name,
    'soundEnabled': soundEnabled,
    'aiSuggestionEnabled': aiSuggestionEnabled,
    _botSchupfKey: botSchupf.name,
  };

  @override
  bool operator ==(Object other) =>
      other is GameOptions &&
      other.opponentDelaySeconds == opponentDelaySeconds &&
      other.autoPassMode == autoPassMode &&
      other.soundEnabled == soundEnabled &&
      other.aiSuggestionEnabled == aiSuggestionEnabled &&
      other.botSchupf == botSchupf;

  @override
  int get hashCode => Object.hash(
    opponentDelaySeconds,
    autoPassMode,
    soundEnabled,
    aiSuggestionEnabled,
    botSchupf,
  );
}

/// Where the [GameOptions] are kept between games.
abstract interface class GameOptionsStore {
  /// The saved options, or the defaults when none are saved.
  Future<GameOptions> load();

  Future<void> save(GameOptions options);
}

class InMemoryGameOptionsStore implements GameOptionsStore {
  InMemoryGameOptionsStore([this._options = const GameOptions()]);

  GameOptions _options;

  @override
  Future<GameOptions> load() async => _options;

  @override
  Future<void> save(GameOptions options) async => _options = options;
}

/// Keeps the options in shared_preferences (localStorage on web).
class SharedPreferencesGameOptionsStore implements GameOptionsStore {
  const SharedPreferencesGameOptionsStore();

  static const storageKey = 'profile.gameOptions';

  @override
  Future<GameOptions> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(storageKey);
    if (raw == null) return const GameOptions();
    final Object? json;
    try {
      json = jsonDecode(raw);
    } on FormatException {
      // Corrupt options fall back to the defaults rather than block a game.
      return const GameOptions();
    }
    return json is Map
        ? GameOptions.fromJson(Map<String, Object?>.from(json))
        : const GameOptions();
  }

  @override
  Future<void> save(GameOptions options) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(storageKey, jsonEncode(options.toJson()));
  }
}
