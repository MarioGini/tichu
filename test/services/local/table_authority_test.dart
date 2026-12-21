import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_match.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/services/local/local_match_runtime.dart';
import 'package:tichu/services/local/table_authority.dart';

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
