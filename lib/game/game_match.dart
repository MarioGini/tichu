import 'package:meta/meta.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';

enum GameMatchConnectionState {
  connecting,
  live,
  reconnecting,
  offline,
  closed,
}

@immutable
class GameMatchConnectionSnapshot {
  final GameMatchConnectionState state;
  final String? detail;
  final DateTime? updatedAt;

  const GameMatchConnectionSnapshot({
    required this.state,
    this.detail,
    this.updatedAt,
  });
}

@immutable
class GameMatchView {
  final String lobbyId;
  final String matchId;
  final String selfPlayerId;
  final int selfSeat;
  final int revision;
  final bool roundAcknowledgementRequired;

  /// The players at the table who have not yet pressed "Start next round"
  /// after the round summary (empty when no acknowledgement is pending).
  final List<String> awaitingRoundAcknowledgement;

  /// Whether a bot took this player's seat while they were offline, until
  /// they act again themselves.
  final bool seatTakenWhileOffline;
  final PlayerSnapshot snapshot;

  const GameMatchView({
    required this.lobbyId,
    required this.matchId,
    required this.selfPlayerId,
    required this.selfSeat,
    required this.revision,
    required this.roundAcknowledgementRequired,
    this.awaitingRoundAcknowledgement = const [],
    this.seatTakenWhileOffline = false,
    required this.snapshot,
  });
}

@immutable
class GameActionSubmission {
  final String clientActionId;
  final GameAction action;

  /// [GameMatchView.revision] of the view the player acted on. A move from
  /// before the player's latest one is refused: on a bad connection it can
  /// arrive that late, and would be played on a turn it was not meant for.
  /// Null when the sender does not say (an older app).
  final int? revision;

  const GameActionSubmission({
    required this.clientActionId,
    required this.action,
    this.revision,
  });
}

@immutable
class RoundSummaryAcknowledgement {
  final String clientActionId;
  final int roundNumber;

  const RoundSummaryAcknowledgement({
    required this.clientActionId,
    required this.roundNumber,
  });
}

/// Authoritative live-match contract for transport-backed gameplay.
///
/// A cloud service should stream [GameMatchView] values that wrap the existing
/// player-specific snapshot with server revision metadata and connection state.
/// Client actions are submitted with idempotency keys so reconnects and retry
/// loops do not double-apply turns.
abstract interface class GameMatchService {
  Stream<GameMatchView> watchMatch(
    String matchId, {
    required String accessToken,
  });

  Stream<GameMatchConnectionSnapshot> watchConnection(
    String matchId, {
    required String accessToken,
  });

  Future<void> submitAction(
    String matchId,
    GameActionSubmission submission, {
    required String accessToken,
  });

  Future<void> acknowledgeRoundSummary(
    String matchId,
    RoundSummaryAcknowledgement acknowledgement, {
    required String accessToken,
  });

  Future<void> leaveMatch(String matchId, {required String accessToken});
}

abstract interface class AdjustableAutomatedActionDelay {
  Future<void> setMatchAutomatedActionDelay(
    String matchId, {
    required String accessToken,
    required Duration delay,
  });
}
