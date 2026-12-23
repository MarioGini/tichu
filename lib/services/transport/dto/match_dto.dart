import 'package:meta/meta.dart';
import 'package:tichu/game/game_match.dart';
import 'package:tichu/services/transport/dto/action_dto.dart';
import 'package:tichu/services/transport/dto/dto_helpers.dart';
import 'package:tichu/services/transport/dto/snapshot_dto.dart';

@immutable
class GameMatchConnectionSnapshotDto {
  final String state;
  final String? detail;
  final String? updatedAt;

  const GameMatchConnectionSnapshotDto({
    required this.state,
    required this.detail,
    required this.updatedAt,
  });

  factory GameMatchConnectionSnapshotDto.fromDomain(
    GameMatchConnectionSnapshot snapshot,
  ) => GameMatchConnectionSnapshotDto(
    state: snapshot.state.name,
    detail: snapshot.detail,
    updatedAt: snapshot.updatedAt?.toIso8601String(),
  );

  factory GameMatchConnectionSnapshotDto.fromJson(Map<String, dynamic> json) =>
      GameMatchConnectionSnapshotDto(
        state: json['state'] as String,
        detail: json['detail'] as String?,
        updatedAt: json['updatedAt'] as String?,
      );

  Map<String, dynamic> toJson() => {
    'state': state,
    'detail': detail,
    'updatedAt': updatedAt,
  };

  GameMatchConnectionSnapshot toDomain() => GameMatchConnectionSnapshot(
    state: enumByName(GameMatchConnectionState.values, state),
    detail: detail,
    updatedAt: updatedAt == null ? null : DateTime.parse(updatedAt!),
  );
}

@immutable
class GameMatchViewDto {
  final String lobbyId;
  final String matchId;
  final String selfPlayerId;
  final int selfSeat;
  final int revision;
  final bool roundAcknowledgementRequired;
  final List<String> awaitingRoundAcknowledgement;
  final bool seatTakenWhileOffline;
  final PlayerSnapshotDto snapshot;

  const GameMatchViewDto({
    required this.lobbyId,
    required this.matchId,
    required this.selfPlayerId,
    required this.selfSeat,
    required this.revision,
    required this.roundAcknowledgementRequired,
    required this.awaitingRoundAcknowledgement,
    required this.seatTakenWhileOffline,
    required this.snapshot,
  });

  factory GameMatchViewDto.fromDomain(GameMatchView view) => GameMatchViewDto(
    lobbyId: view.lobbyId,
    matchId: view.matchId,
    selfPlayerId: view.selfPlayerId,
    selfSeat: view.selfSeat,
    revision: view.revision,
    roundAcknowledgementRequired: view.roundAcknowledgementRequired,
    awaitingRoundAcknowledgement: view.awaitingRoundAcknowledgement,
    seatTakenWhileOffline: view.seatTakenWhileOffline,
    snapshot: PlayerSnapshotDto.fromDomain(view.snapshot),
  );

  factory GameMatchViewDto.fromJson(Map<String, dynamic> json) =>
      GameMatchViewDto(
        lobbyId: json['lobbyId'] as String,
        matchId: json['matchId'] as String,
        selfPlayerId: json['selfPlayerId'] as String,
        selfSeat: (json['selfSeat'] as num).toInt(),
        revision: (json['revision'] as num).toInt(),
        roundAcknowledgementRequired:
            json['roundAcknowledgementRequired'] as bool? ?? false,
        // Absent from hosts of earlier versions.
        awaitingRoundAcknowledgement: [
          for (final id
              in json['awaitingRoundAcknowledgement'] as List? ?? const [])
            id as String,
        ],
        seatTakenWhileOffline: json['seatTakenWhileOffline'] as bool? ?? false,
        snapshot: PlayerSnapshotDto.fromJson(
          Map<String, dynamic>.from(json['snapshot'] as Map),
        ),
      );

  Map<String, dynamic> toJson() => {
    'lobbyId': lobbyId,
    'matchId': matchId,
    'selfPlayerId': selfPlayerId,
    'selfSeat': selfSeat,
    'revision': revision,
    'roundAcknowledgementRequired': roundAcknowledgementRequired,
    'awaitingRoundAcknowledgement': awaitingRoundAcknowledgement,
    'seatTakenWhileOffline': seatTakenWhileOffline,
    'snapshot': snapshot.toJson(),
  };

  GameMatchView toDomain() => GameMatchView(
    lobbyId: lobbyId,
    matchId: matchId,
    selfPlayerId: selfPlayerId,
    selfSeat: selfSeat,
    revision: revision,
    roundAcknowledgementRequired: roundAcknowledgementRequired,
    awaitingRoundAcknowledgement: awaitingRoundAcknowledgement,
    seatTakenWhileOffline: seatTakenWhileOffline,
    snapshot: snapshot.toDomain(),
  );
}

@immutable
class GameActionSubmissionDto {
  final String clientActionId;
  final GameActionDto action;
  final int? revision;

  const GameActionSubmissionDto({
    required this.clientActionId,
    required this.action,
    this.revision,
  });

  factory GameActionSubmissionDto.fromDomain(GameActionSubmission submission) =>
      GameActionSubmissionDto(
        clientActionId: submission.clientActionId,
        action: GameActionDto.fromDomain(submission.action),
        revision: submission.revision,
      );

  factory GameActionSubmissionDto.fromJson(Map<String, dynamic> json) =>
      GameActionSubmissionDto(
        clientActionId: json['clientActionId'] as String,
        action: GameActionDto.fromJson(
          Map<String, dynamic>.from(json['action'] as Map),
        ),
        revision: (json['revision'] as num?)?.toInt(),
      );

  Map<String, dynamic> toJson() => {
    'clientActionId': clientActionId,
    'action': action.toJson(),
    'revision': ?revision,
  };

  GameActionSubmission toDomain() => GameActionSubmission(
    clientActionId: clientActionId,
    action: action.toDomain(),
    revision: revision,
  );
}

@immutable
class RoundSummaryAcknowledgementDto {
  final String clientActionId;
  final int roundNumber;

  const RoundSummaryAcknowledgementDto({
    required this.clientActionId,
    required this.roundNumber,
  });

  factory RoundSummaryAcknowledgementDto.fromDomain(
    RoundSummaryAcknowledgement acknowledgement,
  ) => RoundSummaryAcknowledgementDto(
    clientActionId: acknowledgement.clientActionId,
    roundNumber: acknowledgement.roundNumber,
  );

  factory RoundSummaryAcknowledgementDto.fromJson(Map<String, dynamic> json) =>
      RoundSummaryAcknowledgementDto(
        clientActionId: json['clientActionId'] as String,
        roundNumber: (json['roundNumber'] as num).toInt(),
      );

  Map<String, dynamic> toJson() => {
    'clientActionId': clientActionId,
    'roundNumber': roundNumber,
  };

  RoundSummaryAcknowledgement toDomain() => RoundSummaryAcknowledgement(
    clientActionId: clientActionId,
    roundNumber: roundNumber,
  );
}
