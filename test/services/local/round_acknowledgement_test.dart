import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/engine_state.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_match.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/services/local/local_match_runtime.dart';
import 'package:tichu/services/local/table_authority.dart';

import '../../utils/test_bots.dart';
import 'local_table_fixtures.dart';

/// [StaticMultiplayerEngine] where playing one's last card ends the round.
class _RoundEndingEngine extends StaticMultiplayerEngine {
  @override
  void applyAction(GameEngineState state, GameAction action) {
    super.applyAction(state, action);
    if (state.hands[action.playerId]?.isEmpty ?? false) {
      state.scoreTracker.finalizeRound(state.hands);
    }
  }
}

void main() {
  late TableAuthority service;
  late List<GameSessionHandle> handles;
  late String matchId;

  Future<GameMatchView> viewOf(GameSessionHandle handle) =>
      service.watchMatch(matchId, accessToken: handle.accessToken).first;

  /// Ends round 1: the first seat plays its only card.
  Future<void> endRound() async {
    final host = handles.first;
    final view = await viewOf(host);
    await service.submitAction(
      matchId,
      GameActionSubmission(
        clientActionId: 'last-card',
        action: PlayTurnAction(
          playerId: host.playerId,
          cards: view.snapshot.hand,
        ),
      ),
      accessToken: host.accessToken,
    );
    final ended = await viewOf(host);
    expect(ended.snapshot.scoreState.roundComplete, isTrue);
    expect(ended.roundAcknowledgementRequired, isTrue);
  }

  Future<void> acknowledge(GameSessionHandle handle) =>
      service.acknowledgeRoundSummary(
        matchId,
        RoundSummaryAcknowledgement(
          clientActionId: 'ack-${handle.playerId}',
          roundNumber: 1,
        ),
        accessToken: handle.accessToken,
      );

  Future<bool> nextRoundStarted() async =>
      !(await viewOf(handles[1])).snapshot.scoreState.roundComplete;

  Future<void> setUpTable({
    HeartbeatConfig heartbeatConfig = HeartbeatConfig.disabled,
  }) async {
    final engine = _RoundEndingEngine();
    service = TableAuthority(
      runtimeFactory: () =>
          LocalMatchRuntime(agentFactory: testBots.build, engine: engine),
      projectionEngine: engine,
      heartbeatConfig: heartbeatConfig,
    );
    handles = await createHumanTable(service);
    matchId = handles.first.matchId!;
    await endRound();
  }

  test('the next round waits for every player at the table', () async {
    await setUpTable();
    for (final handle in handles.skip(1)) {
      await acknowledge(handle);
    }
    expect(await nextRoundStarted(), isFalse);

    await acknowledge(handles.first);
    expect(await nextRoundStarted(), isTrue);
  });

  test('every view names the players still to acknowledge', () async {
    await setUpTable();
    Future<List<String>> awaiting() async =>
        (await viewOf(handles.last)).awaitingRoundAcknowledgement;
    expect(await awaiting(), unorderedEquals(handles.map((h) => h.playerId)));

    await acknowledge(handles[1]);
    expect(
      await awaiting(),
      unorderedEquals([
        handles[0].playerId,
        handles[2].playerId,
        handles[3].playerId,
      ]),
    );

    // A player who leaves is no longer waited for, and no longer named.
    await service.leaveMatch(matchId, accessToken: handles[0].accessToken);
    expect(
      await awaiting(),
      unorderedEquals([handles[2].playerId, handles[3].playerId]),
    );
  });

  test('a player who leaves at the round end is not waited for', () async {
    await setUpTable();
    for (final handle in handles.skip(1)) {
      await acknowledge(handle);
    }

    await service.leaveMatch(matchId, accessToken: handles.first.accessToken);
    expect(await nextRoundStarted(), isTrue);
  });

  test('a player who left before the others acknowledged is not waited '
      'for', () async {
    await setUpTable();
    await service.leaveMatch(matchId, accessToken: handles.first.accessToken);
    for (final handle in handles.skip(1)) {
      await acknowledge(handle);
    }
    expect(await nextRoundStarted(), isTrue);
  });

  test('a player whose seat a bot took over is not waited for', () async {
    await setUpTable(
      heartbeatConfig: const HeartbeatConfig(
        timeout: Duration(milliseconds: 200),
      ),
    );
    for (final handle in handles.skip(1)) {
      await acknowledge(handle);
    }

    // Everyone but the first player keeps sending heartbeats.
    await Future<void>.delayed(const Duration(milliseconds: 250));
    for (final handle in handles.skip(1)) {
      await service.sendMatchHeartbeat(
        matchId,
        accessToken: handle.accessToken,
      );
    }
    service.sweepHeartbeats();
    await pumpEventQueue();
    expect(await nextRoundStarted(), isTrue);
  });
}
