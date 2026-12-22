import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_match.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/services/local/local_match_runtime.dart';
import 'package:tichu/services/local/table_authority.dart';
import 'package:tichu/services/request_rejected_exception.dart';

import '../../utils/test_bots.dart';
import 'local_table_fixtures.dart';

void main() {
  group('TableAuthority multiplayer contract', () {
    late StaticMultiplayerEngine engine;
    late TableAuthority service;

    setUp(() {
      engine = StaticMultiplayerEngine();
      service = TableAuthority(
        runtimeFactory: () =>
            LocalMatchRuntime(agentFactory: testBots.build, engine: engine),
        projectionEngine: engine,
      );
    });

    test('streams player-specific match views for multiple humans', () async {
      final handles = await createHumanTable(service);
      final host = handles[0];
      final partner = handles[2];
      final matchId = host.matchId!;

      final hostView = await service
          .watchMatch(matchId, accessToken: host.accessToken)
          .first;
      final partnerView = await service
          .watchMatch(matchId, accessToken: partner.accessToken)
          .first;

      expect(hostView.selfPlayerId, host.playerId);
      expect(partnerView.selfPlayerId, partner.playerId);
      expect(hostView.snapshot.hand, isNotEmpty);
      expect(partnerView.snapshot.hand, isNotEmpty);
      expect(hostView.snapshot.hand, isNot(partnerView.snapshot.hand));
      expect(hostView.snapshot.players, hasLength(4));
      expect(partnerView.snapshot.opponentCardCounts[host.playerId], 1);
    });

    test('accepts moves players make at the same time', () async {
      // The real engine: every seat decides on a Grand Tichu at once.
      final realService = TableAuthority(runtimeFactory: testRuntime);
      final handles = await createHumanTable(realService);
      final matchId = handles.first.matchId!;
      final views = [
        for (final handle in handles)
          await realService
              .watchMatch(matchId, accessToken: handle.accessToken)
              .first,
      ];
      expect(views.first.snapshot.phase, GamePhase.grandTichu);

      // Each decides on the view it saw before any of the others moved.
      for (final (index, handle) in handles.indexed) {
        await realService.submitAction(
          matchId,
          GameActionSubmission(
            clientActionId: 'grand-tichu-$index',
            action: GrandTichuDecisionAction(
              playerId: handle.playerId,
              call: false,
            ),
          ),
          accessToken: handle.accessToken,
        );
      }

      final after = await realService
          .watchMatch(matchId, accessToken: handles.first.accessToken)
          .first;
      expect(after.revision, greaterThan(views.last.revision));
      expect(after.snapshot.phase, GamePhase.schupf);
    });

    test("a move from before the player's latest one is refused", () async {
      final realService = TableAuthority(runtimeFactory: testRuntime);
      addTearDown(realService.dispose);
      final handles = await createHumanTable(realService);
      final matchId = handles.first.matchId!;
      Future<GameMatchView> viewOf(int seat) => realService
          .watchMatch(matchId, accessToken: handles[seat].accessToken)
          .first;
      var sent = 0;
      Future<void> submit(int seat, GameAction action, int revision) =>
          realService.submitAction(
            matchId,
            GameActionSubmission(
              clientActionId: 'action-${sent++}',
              action: action,
              revision: revision,
            ),
            accessToken: handles[seat].accessToken,
          );
      Future<void> now(int seat, GameAction action) async =>
          submit(seat, action, (await viewOf(seat)).revision);

      for (final (seat, handle) in handles.indexed) {
        await now(
          seat,
          GrandTichuDecisionAction(playerId: handle.playerId, call: false),
        );
      }
      for (final (seat, handle) in handles.indexed) {
        final hand = (await viewOf(seat)).snapshot.hand;
        await now(
          seat,
          SchupfAction(
            playerId: handle.playerId,
            toLeft: hand[0],
            toPartner: hand[1],
            toRight: hand[2],
          ),
        );
      }
      for (final (seat, handle) in handles.indexed) {
        await now(seat, AcknowledgeSchupfAction(playerId: handle.playerId));
      }
      await pumpEventQueue();

      int seatOf(GameMatchView view) => handles.indexWhere(
        (handle) => handle.playerId == view.snapshot.currentPlayerId,
      );
      final lead = await viewOf(0);
      final leader = seatOf(lead);
      final leaderId = handles[leader].playerId;
      final leaderView = await viewOf(leader);
      // Two taps on a bad connection, both decided on the same view.
      final first = leaderView.snapshot.hand.firstWhere(
        (card) => card.face == CardFace.mahJong,
      );
      final second = leaderView.snapshot.hand.firstWhere(
        (card) => card.face.isRank,
      );
      await submit(
        leader,
        PlayTurnAction(playerId: leaderId, cards: [first]),
        leaderView.revision,
      );
      await pumpEventQueue();
      // Everyone passes: the leader has the lead again.
      for (var i = 0; i < 3; i++) {
        final seat = seatOf(await viewOf(0));
        await now(seat, PassAction(playerId: handles[seat].playerId));
        await pumpEventQueue();
      }
      expect(seatOf(await viewOf(0)), leader);

      final late = PlayTurnAction(playerId: leaderId, cards: [second]);
      await expectLater(
        submit(leader, late, leaderView.revision),
        throwsA(isA<RequestRejectedException>()),
      );
      expect((await viewOf(leader)).snapshot.hand, hasLength(13));
      // The same play, decided on what is on the table now, is fine.
      await now(leader, late);
      await pumpEventQueue();
      expect((await viewOf(leader)).snapshot.hand, hasLength(12));
    });

    test('deduplicates repeated client action ids', () async {
      final handles = await createHumanTable(service);
      final host = handles[0];
      final matchId = host.matchId!;

      final initialView = await service
          .watchMatch(matchId, accessToken: host.accessToken)
          .first;

      await service.submitAction(
        matchId,
        GameActionSubmission(
          clientActionId: 'retryable-pass',
          action: PassAction(playerId: host.playerId),
        ),
        accessToken: host.accessToken,
      );

      final afterFirstSubmit = await service
          .watchMatch(matchId, accessToken: host.accessToken)
          .first;

      await service.submitAction(
        matchId,
        GameActionSubmission(
          clientActionId: 'retryable-pass',
          action: PassAction(playerId: host.playerId),
        ),
        accessToken: host.accessToken,
      );

      final afterDuplicateSubmit = await service
          .watchMatch(matchId, accessToken: host.accessToken)
          .first;

      expect(afterFirstSubmit.revision, greaterThan(initialView.revision));
      expect(afterDuplicateSubmit.revision, afterFirstSubmit.revision);
    });
  });
}
