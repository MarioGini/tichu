import 'dart:async';
import 'dart:convert';

import 'package:tichu/game/game_exceptions.dart';
import 'package:tichu/game/record/uuid.dart';
import 'package:tichu/services/peer/peer_network.dart';
import 'package:tichu/services/request_rejected_exception.dart';

/// Talks to the devices hosting the games this device joined: requests
/// with answers, and watches that the host pushes every change of.
class PeerClient {
  PeerClient(
    this._network, {
    this.timeout = const Duration(seconds: 10),
    this.renewInterval = const Duration(seconds: 10),
  }) {
    _inboxSubscription = _network.inbox.listen(_onMessage);
  }

  final PeerNetwork _network;

  /// How long a request waits for the host's answer.
  final Duration timeout;

  /// How often a watch is renewed; the host ends watches not renewed and
  /// counts a player gone whose watches all ended.
  final Duration renewInterval;

  late final StreamSubscription<Map<String, dynamic>> _inboxSubscription;
  final Map<String, Completer<Map<String, dynamic>>> _pending = {};
  final Map<String, _Watch> _watches = {};

  Future<void> dispose() async {
    await _inboxSubscription.cancel();
    for (final watch in _watches.values.toList()) {
      await watch.close();
    }
  }

  /// Sends [action] to [host] and returns its result. Throws what the host
  /// threw ([RequestRejectedException], [IllegalActionException]), or
  /// [HostUnreachableException] when it does not answer in time.
  Future<Map<String, dynamic>> request(
    String host,
    String action,
    Map<String, dynamic> body,
  ) async {
    final id = generateUuidV4();
    final answer = Completer<Map<String, dynamic>>();
    _pending[id] = answer;
    try {
      await _network.ready.timeout(timeout);
      await _network
          .send(host, {
            'kind': 'request',
            'id': id,
            'action': action,
            'body': body,
          })
          .timeout(timeout);
      return await answer.future.timeout(timeout);
    } on TimeoutException {
      throw const HostUnreachableException();
    } on HostUnreachableException {
      rethrow;
    } on RequestRejectedException {
      rethrow;
    } on IllegalActionException {
      rethrow;
    } on Exception {
      // Sending failed: this device is offline.
      throw const HostUnreachableException();
    } finally {
      _pending.remove(id);
    }
  }

  /// The values of a watch on [host] named after [key], started and renewed
  /// with [action] and [body]. Each watch gets its own id, so ending one
  /// never ends another of the same seat (Back, then Rejoin). A host that stops answering is reported once
  /// (as [HostUnreachableException]) while renewing goes on; a refusal or
  /// a closed game ends the stream with a [RequestRejectedException].
  Stream<Map<String, dynamic>> watch(
    String host, {
    required String key,
    required String action,
    required Map<String, dynamic> body,
  }) {
    final watchId = generateUuidV4();
    final watchKey = '$key:$watchId';
    final watchBody = {...body, 'watchId': watchId};
    late final _Watch watch;
    final controller = StreamController<Map<String, dynamic>>(
      onListen: () {
        _watches[watchKey] = watch;
        unawaited(watch.renew());
      },
      onCancel: () async {
        _watches.remove(watchKey);
        await watch.close();
        // Best effort: the host also ends it once it is not renewed.
        unawaited(
          request(host, 'unwatch', {...watchBody, 'key': watchKey})
              .then<void>((_) {})
              .catchError((Object _) {}, test: (e) => e is Exception),
        );
      },
    );
    watch = _Watch(
      controller: controller,
      renewInterval: renewInterval,
      renewOnce: () => request(host, action, watchBody),
    );
    return controller.stream;
  }

  void _onMessage(Map<String, dynamic> message) {
    switch (message['kind']) {
      case 'response':
        final answer = _pending[message['id']];
        if (answer == null || answer.isCompleted) return;
        final result = message['result'];
        final errorMessage = '${message['message'] ?? 'Refused.'}';
        switch (message['error']) {
          case null when result is Map:
            answer.complete(Map<String, dynamic>.from(result));
          case 'illegal':
            answer.completeError(IllegalActionException(errorMessage));
          default:
            answer.completeError(RequestRejectedException(errorMessage));
        }
      case 'push':
        final watch = _watches[message['key']];
        final seq = message['seq'];
        if (watch == null || seq is! int) return;
        if (message['type'] == 'closed') {
          unawaited(
            watch.fail(const RequestRejectedException('The game was closed.')),
          );
          return;
        }
        final value = message['value'];
        if (value is Map) watch.offer(seq, Map<String, dynamic>.from(value));
    }
  }
}

class _Watch {
  _Watch({
    required this.controller,
    required Duration renewInterval,
    required this.renewOnce,
  }) {
    _timer = Timer.periodic(renewInterval, (_) => unawaited(renew()));
  }

  final StreamController<Map<String, dynamic>> controller;
  final Future<Map<String, dynamic>> Function() renewOnce;
  late final Timer _timer;
  int _lastSeq = -1;
  String? _lastSignature;
  bool _unreachableReported = false;

  Future<void> renew() async {
    if (controller.isClosed) return;
    try {
      final result = await renewOnce();
      _unreachableReported = false;
      final seq = result['seq'];
      final value = result['value'];
      if (seq is int && value is Map) {
        offer(seq, Map<String, dynamic>.from(value));
      }
    } on HostUnreachableException catch (error) {
      if (!_unreachableReported && !controller.isClosed) {
        _unreachableReported = true;
        controller.addError(error);
      }
    } on RequestRejectedException catch (error) {
      await fail(error);
    }
  }

  /// Emits [value] unless a newer one was emitted or it did not change.
  void offer(int seq, Map<String, dynamic> value) {
    if (seq <= _lastSeq || controller.isClosed) return;
    _lastSeq = seq;
    final signature = jsonEncode(value);
    if (signature == _lastSignature) return;
    _lastSignature = signature;
    controller.add(value);
  }

  Future<void> fail(Object error) async {
    if (controller.isClosed) return;
    controller.addError(error);
    await close();
  }

  Future<void> close() async {
    _timer.cancel();
    if (!controller.isClosed) await controller.close();
  }
}
