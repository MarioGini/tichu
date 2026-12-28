import 'dart:async';
import 'dart:convert';

import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_match.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/services/transport/game_json.dart';
import 'package:tichu/services/transport/session_json.dart';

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
    // Over the network and back.
    final received = matchViewFromJson(_sent(matchViewToJson(view)));
    _latestView = received;
    _matchController.add(received);
  }

  static Json _sent(Json json) => jsonDecode(jsonEncode(json)) as Json;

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
    final received = submissionFromJson(_sent(submissionToJson(submission)));
    submissions.add(received);
    actions.add(received.action);
    await holdAnswers?.future;
  }

  @override
  Future<void> acknowledgeRoundSummary(
    String matchId,
    RoundSummaryAcknowledgement acknowledgement, {
    required String accessToken,
  }) async {
    acknowledgements.add(
      acknowledgementFromJson(_sent(acknowledgementToJson(acknowledgement))),
    );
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
