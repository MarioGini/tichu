import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_exceptions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/services/local/local_match_runtime.dart';
import 'package:tichu/services/request_rejected_exception.dart';

import '../../utils/test_bots.dart';
import 'local_match_runtime_fakes.dart';

void main() {
  group('LocalMatchRuntime', () {
    test('throws for unknown game id operations', () async {
      final backend = LocalMatchRuntime(
        agentFactory: testBots.build,
        engine: SetUpEngine(playPhase),
      );

      expect(
        () => backend.watchGameState('missing'),
        throwsA(isA<RequestRejectedException>()),
      );
      expect(
        () => backend.startGame('missing'),
        throwsA(isA<RequestRejectedException>()),
      );
      expect(
        () => backend.startNewRound('missing'),
        throwsA(isA<RequestRejectedException>()),
      );
      expect(
        () => backend.submitAction('missing', const PassAction(playerId: 'p0')),
        throwsA(isA<RequestRejectedException>()),
      );
    });

    test('createGame emits snapshots on start and new round', () async {
      final backend = LocalMatchRuntime(
        agentFactory: testBots.build,
        engine: SetUpEngine(playPhase),
      );
      final gameId = await backend.createGame(fxPlayers);

      final gameStream = backend.watchGameState(gameId);
      final snapshotFuture = gameStream.first;
      await backend.startGame(gameId);
      final snapshot = await snapshotFuture;
      expect(snapshot.gameId, gameId);

      final roundSnapshotFuture = backend.watchGameState(gameId).first;
      await backend.startNewRound(gameId);
      final roundSnapshot = await roundSnapshotFuture;
      expect(roundSnapshot.gameId, gameId);
      await backend.disposeGame(gameId);
    });

    test('blocks new action while awaiting opponent confirmation', () async {
      final engine = SetUpEngine(playPhase);
      final backend = LocalMatchRuntime(
        agentFactory: testBots.build,
        engine: engine,
      );
      final gameId = await backend.createGame(fxPlayers);

      await backend.submitAction(
        gameId,
        PlayTurnAction(
          playerId: 'p0',
          cards: [fxCard(CardFace.two, CardColor.values.first)],
        ),
      );

      expect(
        () => backend.submitAction(gameId, const PassAction(playerId: 'p0')),
        throwsA(isA<IllegalActionException>()),
      );

      await backend.disposeGame(gameId);
    });

    /// The agent of the bot at seat 0 of [automatedLeadPlayers]; [action] is
    /// its turn.
    FakePlayerAgent bot(GameAction action) => FakePlayerAgent(
      seat: 0,
      action: action,
      schupfAction: SchupfAction(
        playerId: 'p0',
        toLeft: fxCard(CardFace.two, CardColor.values.first),
        toPartner: fxCard(CardFace.three, CardColor.values.first),
        toRight: fxCard(CardFace.four, CardColor.values.first),
      ),
      dragonSeat: 1,
    );
    const pass = PassAction(playerId: 'p0');

    test('confirm applies the staged turn of a bot', () async {
      final engine = SetUpEngine(playPhase);
      final turn = PlayTurnAction(
        playerId: 'p0',
        cards: [fxCard(CardFace.two, CardColor.values.first)],
      );
      final backend = LocalMatchRuntime(
        agentFactory: (_) => bot(turn),
        engine: engine,
      );
      final gameId = await backend.createGame(automatedLeadPlayers);
      await backend.startGame(gameId);
      expect(engine.appliedActions, isEmpty);
      expect(
        (await backend.watchGameState(gameId).first).pendingOpponentCards,
        turn.cards,
      );

      await backend.submitAction(
        gameId,
        const ConfirmOpponentTurnAction(playerId: 'p1'),
      );
      expect(engine.appliedActions, [turn]);
      await backend.disposeGame(gameId);
    });

    test('a bot gives its Dragon trick away', () async {
      final dragon = fxCard(CardFace.dragon, CardColor.special);
      final engine = SetUpEngine((state) {
        playPhase(state);
        state
          ..currentSeat = 1
          ..pendingDragonGiveBy = 0
          ..trickCards.add(dragon);
      });
      final backend = LocalMatchRuntime(
        agentFactory: (_) => bot(pass),
        engine: engine,
      );
      final gameId = await backend.createGame(automatedLeadPlayers);
      await backend.startGame(gameId);

      final gift = engine.appliedActions.single as GiveDragonAction;
      expect(gift.targetPlayerId, 'p1');
      await backend.disposeGame(gameId);
    });

    test('a bot passes its cards and accepts those passed to it', () async {
      final engine = SetUpEngine((state) {
        playPhase(state);
        state
          ..hands[3] = state.hands[3].plus([
            fxCard(CardFace.mahJong, CardColor.special),
          ])
          ..phase = GamePhase.schupf;
        // The people chose already.
        for (var seat = 1; seat < 4; seat++) {
          final hand = state.hands[seat].cards;
          state.schupf[seat] = SchupfAction(
            playerId: 'p$seat',
            toLeft: hand[0],
            toPartner: hand[1],
            toRight: hand[2],
          );
        }
      });
      final backend = LocalMatchRuntime(
        agentFactory: (_) => bot(pass),
        engine: engine,
      );
      await backend.setAutomatedActionDelay(Duration.zero);
      final gameId = await backend.createGame(automatedLeadPlayers);
      await backend.startGame(gameId);

      expect(engine.appliedActions, [
        isA<SchupfAction>(),
        isA<AcknowledgeSchupfAction>(),
      ]);
      final snapshot = await backend.watchGameState(gameId).first;
      expect(snapshot.phase, GamePhase.play);
      expect(snapshot.schupfUnread, [false, true, true, true]);
      await backend.disposeGame(gameId);
    });
  });
}
