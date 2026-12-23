import 'dart:async';
import 'dart:convert';

import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_match.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/services/transport/dto/match_dto.dart' as match_dto;

class FakeGameMatchService
    implements GameMatchService, AdjustableAutomatedActionDelay {
  FakeGameMatchService({
    this.matchId = 'test-game',
    this.lobbyId = 'test-lobby',
    this.playerId = 'player-0',
    this.selfSeat = 0,
    this.accessToken = 'test-token',
  }) : sessionHandle = GameSessionHandle(
         lobbyId: lobbyId,
         playerId: playerId,
         accessToken: accessToken,
         seat: selfSeat,
         matchId: matchId,
       );

  final String matchId;
  final String lobbyId;
  final String playerId;
  final int selfSeat;
  final String accessToken;
  final GameSessionHandle sessionHandle;

  final StreamController<GameMatchView> _matchController =
      StreamController<GameMatchView>.broadcast();
  final List<GameAction> actions = <GameAction>[];
  final List<GameActionSubmission> submissions = <GameActionSubmission>[];
  final List<RoundSummaryAcknowledgement> acknowledgements =
      <RoundSummaryAcknowledgement>[];
  Duration? automatedActionDelay;

  /// Holds back the answer to every action until it completes.
  Completer<void>? holdAnswers;
  GameMatchView? _latestView;

  void emit(
    PlayerSnapshot snapshot, {
    int revision = 1,
    bool roundAcknowledgementRequired = false,
    List<String> awaitingRoundAcknowledgement = const [],
    int? selfSeat,
    bool seatTakenWhileOffline = false,
  }) {
    final resolvedSelfSeat =
        selfSeat ??
        snapshot.players.firstWhere((player) => player.id == playerId).seat;
    final view = GameMatchView(
      lobbyId: lobbyId,
      matchId: matchId,
      selfPlayerId: playerId,
      selfSeat: resolvedSelfSeat,
      revision: revision,
      roundAcknowledgementRequired: roundAcknowledgementRequired,
      awaitingRoundAcknowledgement: awaitingRoundAcknowledgement,
      seatTakenWhileOffline: seatTakenWhileOffline,
      snapshot: snapshot,
    );
    final dto = match_dto.GameMatchViewDto.fromDomain(view);
    final roundTrippedView = match_dto.GameMatchViewDto.fromJson(
      Map<String, dynamic>.from(jsonDecode(jsonEncode(dto.toJson())) as Map),
    ).toDomain();
    _latestView = roundTrippedView;
    _matchController.add(roundTrippedView);
  }

  Future<void> close() async {
    await _matchController.close();
  }

  @override
  Stream<GameMatchView> watchMatch(
    String matchId, {
    required String accessToken,
  }) async* {
    final latestView = _latestView;
    if (latestView != null) {
      yield latestView;
    }
    yield* _matchController.stream;
  }

  @override
  Stream<GameMatchConnectionSnapshot> watchConnection(
    String matchId, {
    required String accessToken,
  }) async* {
    yield const GameMatchConnectionSnapshot(
      state: GameMatchConnectionState.live,
    );
  }

  @override
  Future<void> submitAction(
    String matchId,
    GameActionSubmission submission, {
    required String accessToken,
  }) async {
    final dto = match_dto.GameActionSubmissionDto.fromDomain(submission);
    final roundTrippedSubmission = match_dto.GameActionSubmissionDto.fromJson(
      Map<String, dynamic>.from(jsonDecode(jsonEncode(dto.toJson())) as Map),
    ).toDomain();
    submissions.add(roundTrippedSubmission);
    actions.add(roundTrippedSubmission.action);
    await holdAnswers?.future;
  }

  @override
  Future<void> acknowledgeRoundSummary(
    String matchId,
    RoundSummaryAcknowledgement acknowledgement, {
    required String accessToken,
  }) async {
    final dto = match_dto.RoundSummaryAcknowledgementDto.fromDomain(
      acknowledgement,
    );
    final roundTrippedAcknowledgement =
        match_dto.RoundSummaryAcknowledgementDto.fromJson(
          Map<String, dynamic>.from(
            jsonDecode(jsonEncode(dto.toJson())) as Map,
          ),
        ).toDomain();
    acknowledgements.add(roundTrippedAcknowledgement);
  }

  @override
  Future<void> leaveMatch(
    String matchId, {
    required String accessToken,
  }) async {}

  @override
  Future<void> setMatchAutomatedActionDelay(
    String matchId, {
    required String accessToken,
    required Duration delay,
  }) async {
    automatedActionDelay = delay;
  }
}
