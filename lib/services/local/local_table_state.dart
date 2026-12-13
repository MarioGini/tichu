part of 'table_authority.dart';

/// Shared state of [TableAuthority]; the part files add the match API
/// (mixin) and private helpers (extensions) on top of it.
abstract class _LocalTableBase {
  _LocalTableBase({
    LocalMatchRuntime Function()? runtimeFactory,
    GameEngine? projectionEngine,
    GameTableProjectionStore? projectionStore,
    this._heartbeatConfig = HeartbeatConfig.disabled,
  }) : _runtimeFactory = runtimeFactory ?? LocalMatchRuntime.new,
       _projectionEngine = projectionEngine ?? GameEngineImpl(),
       _projectionStore =
           projectionStore ?? const NoopGameTableProjectionStore() {
    if (_heartbeatConfig.enabled) {
      _heartbeatSweepTimer = Timer.periodic(
        _heartbeatConfig.sweepInterval,
        (_) => sweepHeartbeats(),
      );
    }
  }

  final LocalMatchRuntime Function() _runtimeFactory;
  final GameEngine _projectionEngine;
  final GameTableProjectionStore _projectionStore;
  final HeartbeatConfig _heartbeatConfig;
  Timer? _heartbeatSweepTimer;
  DateTime? _lastSweepAt;
  final Random _random = Random();
  final Map<String, _LocalLobbyState> _lobbies = {};
  final Map<String, String> _lobbyIdByJoinCode = {};
  int _nextPlayerId = 0;

  /// The id of each lobby that changed or closed, as it happens.
  final StreamController<String> _lobbyChanges =
      StreamController<String>.broadcast(sync: true);

  void sweepHeartbeats();

  void dispose() {
    _heartbeatSweepTimer?.cancel();
    _heartbeatSweepTimer = null;
    unawaited(_lobbyChanges.close());
  }
}
