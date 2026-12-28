import 'dart:async';

import 'package:tichu/agents/player_agent.dart';
import 'package:tichu/game/engine_state.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';

/// Mutable state for a single local game session.
class LocalGameState {
  LocalGameState(this.engineState);

  final GameEngineState engineState;
  final StreamController<GameSnapshot> _controller =
      StreamController<GameSnapshot>.broadcast();
  GameSnapshot? _latest;

  /// The bots by seat, built when they first decide in a round.
  final List<PlayerAgent?> agents = List.filled(4, null);

  /// The seats of bots already asked about a Tichu before the schupf.
  final Set<int> preSchupfDecided = {};

  /// A bot's move shown to the table before it is applied: a turn once a
  /// player confirms it (`awaitsConfirmation`), a schupf after a delay.
  ({int seat, GameAction action, bool awaitsConfirmation})? pending;

  bool get awaitsConfirmation => pending?.awaitsConfirmation ?? false;

  /// The bot run in progress; later requests join it ([aiRerun]).
  Future<void>? aiRun;
  bool aiRerun = false;

  /// What the table shows now; it outlives later actions.
  GameSnapshot snapshot() {
    final action = pending?.action;
    return GameSnapshot.of(
      engineState.copy(),
      pendingOpponentSeat: pending?.seat,
      pendingOpponentCards: switch (action) {
        PlayTurnAction(:final cards) => cards,
        SchupfAction(:final cards) => cards,
        _ => const [],
      },
      pendingOpponentPass: action is PassAction,
      opponentAwaitingConfirmation: awaitsConfirmation,
    );
  }

  void emitSnapshot() {
    // A bot still thinking when its game is disposed publishes nothing.
    if (!_controller.isClosed) _controller.add(_latest = snapshot());
  }

  /// The current snapshot and every later one.
  Stream<GameSnapshot> watchSnapshots() =>
      Stream<GameSnapshot>.multi((listener) {
        if (_latest case final latest?) listener.add(latest);
        final subscription = _controller.stream.listen(
          listener.add,
          onDone: listener.close,
        );
        listener.onCancel = subscription.cancel;
      }, isBroadcast: true);

  Future<void> close() => _controller.close();
}
