import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/services/sound_effects.dart';

class _FakeSound implements Sound {
  _FakeSound({this.loadError, this.playError, this.loading});

  final Object? loadError;
  final Object? playError;
  final Future<void>? loading;
  int plays = 0;
  bool disposed = false;

  @override
  Future<void> load() async {
    await loading;
    if (loadError case final error?) return Future.error(error);
  }

  @override
  Future<void> play() async {
    if (playError case final error?) return Future.error(error);
    plays++;
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async => disposed = true;
}

void main() {
  /// A board handing out [sounds] one after another.
  SoundBoard boardOf(List<_FakeSound> sounds) {
    final next = sounds.iterator;
    return SoundBoard(
      create: (_) => (next..moveNext()).current,
      patience: const Duration(milliseconds: 20),
    );
  }

  test('a preloaded sound is loaded once and plays every time', () async {
    final sound = _FakeSound();
    final board = boardOf([sound]);
    await board.preload(['bomb']);
    expect(await board.play('bomb'), isTrue);
    expect(await board.play('bomb'), isTrue);
    expect(sound.plays, 2);
  });

  test('a sound that did not load is loaded again', () async {
    final offline = _FakeSound(loadError: Exception('offline'));
    final online = _FakeSound();
    final board = boardOf([offline, online]);
    await board.preload(['bomb']);
    expect(offline.disposed, isTrue);
    expect(await board.play('bomb'), isTrue);
    expect(online.plays, 1);
  });

  test('a sound that did not play is loaded again', () async {
    // Browsers reject with JavaScript errors, which are no Exceptions.
    final broken = _FakeSound(playError: 'NotAllowedError');
    final fresh = _FakeSound();
    final board = boardOf([broken, fresh]);
    expect(await board.play('bomb'), isFalse);
    expect(broken.disposed, isTrue);
    expect(await board.play('bomb'), isTrue);
    expect(fresh.plays, 1);
  });

  test('a sound that loads too late is skipped, not played late', () async {
    final loaded = Completer<void>();
    final slow = _FakeSound(loading: loaded.future);
    final board = boardOf([slow]);
    final played = board.play('bomb');
    await Future<void>.delayed(const Duration(milliseconds: 40));
    loaded.complete();
    expect(await played, isFalse);
    expect(slow.plays, 0);
    expect(await board.play('bomb'), isTrue);
  });
}
