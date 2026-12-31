import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';

/// The game's sounds. On the web (phones included) they play as media, at
/// the media volume.
abstract final class SoundEffects {
  // Below assets/, as [AssetSource] wants them; sources in doc/sounds.md.
  static const String _dogAsset = 'sfx/dog.mp3';
  static const String _bombAsset = 'sfx/bomb.mp3';
  // Synthesized by tool/call_sounds.py.
  static const String _tichuAsset = 'sfx/tichu.mp3';
  static const String _grandTichuAsset = 'sfx/grand_tichu.mp3';

  static final SoundBoard _board = SoundBoard(create: _AudioPlayerSound.new);
  static bool _enabled = true;

  static bool get enabled => _enabled;

  static set enabled(bool value) {
    _enabled = value;
    if (!value) unawaited(_board.stop());
  }

  /// Loads the sounds, so that they start on time and also play while the
  /// device is offline.
  static Future<void> preload() =>
      _board.preload([_dogAsset, _bombAsset, _tichuAsset, _grandTichuAsset]);

  static Future<void> playDog() => _play(_dogAsset, SystemSoundType.click);

  static Future<void> playBomb() => _play(_bombAsset, SystemSoundType.alert);

  static Future<void> playTichu() => _play(_tichuAsset, SystemSoundType.alert);

  static Future<void> playGrandTichu() =>
      _play(_grandTichuAsset, SystemSoundType.alert);

  static Future<void> _play(String asset, SystemSoundType fallback) async {
    if (!_enabled) return;
    if (!await _board.play(asset)) await SystemSound.play(fallback);
  }
}

abstract interface class Sound {
  /// Loads it; to be done before the first [play].
  Future<void> load();

  /// Plays it from the start.
  Future<void> play();
  Future<void> stop();
  Future<void> dispose();
}

/// Keeps sounds loaded. One that fails to load or play (e.g. without a
/// connection) is dropped and loaded afresh the next time it is needed: no
/// failure silences the rest of the session.
class SoundBoard {
  SoundBoard({
    required this._create,
    this._patience = const Duration(seconds: 2),
  });

  final Sound Function(String asset) _create;

  /// How long [play] waits for a sound still loading: later it would no
  /// longer fit what is on the table.
  final Duration _patience;

  final Map<String, Future<Sound?>> _sounds = {};

  Future<void> preload(List<String> assets) => Future.wait(assets.map(_load));

  /// Plays [asset]; false when it cannot be played now.
  Future<bool> play(String asset) async {
    final waited = Stopwatch()..start();
    final sound = await _load(asset);
    if (sound == null || waited.elapsed > _patience) return false;
    final played = await _succeeds(sound.play);
    if (!played) {
      unawaited(_sounds.remove(asset));
      await _succeeds(sound.dispose);
    }
    return played;
  }

  Future<void> stop() async {
    for (final loading in _sounds.values.toList()) {
      final sound = await loading;
      if (sound != null) await _succeeds(sound.stop);
    }
  }

  /// The sound of [asset], or null when it does not load.
  Future<Sound?> _load(String asset) => _sounds[asset] ??= () async {
    final sound = _create(asset);
    if (await _succeeds(sound.load)) return sound;
    unawaited(_sounds.remove(asset));
    await _succeeds(sound.dispose);
    return null;
  }();

  /// Whether [action] completes. Browsers fail with JavaScript errors,
  /// which are not [Exception]s; only a Dart [Error] is a bug.
  Future<bool> _succeeds(Future<void> Function() action) async {
    try {
      await action();
      return true;
    } on Object catch (error) {
      if (error is Error) rethrow;
      return false;
    }
  }
}

/// A [Sound] with a player of its own, which keeps it loaded.
class _AudioPlayerSound implements Sound {
  _AudioPlayerSound(this._asset);

  final String _asset;
  final AudioPlayer _player = AudioPlayer();

  @override
  Future<void> load() async {
    await _player.setReleaseMode(ReleaseMode.stop);
    await _player.setSource(AssetSource(_asset));
  }

  @override
  Future<void> play() async {
    await _player.stop();
    await _player.resume();
  }

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> dispose() => _player.dispose();
}
