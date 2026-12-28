import 'dart:async';

import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/record/game_record.dart';
import 'package:tichu/game/record/game_record_store.dart';
import 'package:tichu/game/record/round_log.dart';
import 'package:tichu/game/scoring/score_state.dart';

/// A [GameEngine] that writes a [GameRecord] of every game it runs: every
/// action, of people and bots alike, passes through [applyAction]. The
/// record is saved to [store] after every change.
class RecordingGameEngine extends GameEngine {
  RecordingGameEngine({
    super.random,
    this.store,
    this.botDescription,
    this.onSaved,
  });

  /// Called after each save attempt (with the error, if it failed).
  final void Function(String gameId, Object? error)? onSaved;

  final GameRecordStore? store;

  /// Describes the bots as they play now, asked at every deal.
  final String Function()? botDescription;

  final Map<String, GameRecord> _records = {};
  final Map<String, StreamController<GameRecord>> _controllers = {};
  final Map<String, _SaveQueue> _saves = {};

  /// The record of [gameId], if this engine created that game.
  GameRecord? recordFor(String gameId) => _records[gameId];

  /// Emits the record of [gameId] each time it changes.
  Stream<GameRecord> watchRecord(String gameId) => _controllers
      .putIfAbsent(gameId, StreamController<GameRecord>.broadcast)
      .stream;

  /// Completes once every pending save of [gameId] has finished.
  Future<void> flush(String gameId) =>
      _saves[gameId]?.idle ?? Future<void>.value();

  @override
  GameEngineState createGame({
    required String gameId,
    required List<GamePlayer> players,
    int targetScore = 1000,
  }) {
    final state = super.createGame(
      gameId: gameId,
      players: players,
      targetScore: targetScore,
    );
    _records[gameId] = GameRecord(
      id: gameId,
      players: state.players,
      targetScore: targetScore,
    );
    _recordDeal(state);
    return state;
  }

  @override
  void startNewRound(GameEngineState state) {
    super.startNewRound(state);
    _recordDeal(state);
  }

  void _recordDeal(GameEngineState state) {
    final record = _records[state.gameId];
    if (record == null) return;
    final round = state.score.roundNumber;
    record.roundsPlayed = round;
    if (botDescription?.call() case final bots?) record.noteBots(round, bots);
    final log = RoundLog(round: round);
    for (var seat = 0; seat < 4; seat++) {
      log.firstCards[seat].addAll(state.hands[seat]);
    }
    record.roundLogs.add(log);
    _changed(record);
  }

  @override
  void applyAction(GameEngineState state, GameAction action) {
    final (phase, turn) = (state.phase, state.currentSeat);
    super.applyAction(state, action);
    final record = _records[state.gameId];
    if (record == null) return;

    final seat = state.seatOf(action.playerId);
    final log = record.roundLogs.last;
    switch (action) {
      case GrandTichuDecisionAction():
        if (state.score.tichuCalls[seat] == TichuCall.grandTichu) {
          log.addGrandTichu(seat);
        }
      case CallTichuAction():
        log.addTichu(seat);
      case SchupfAction():
        log.addSchupf(seat, state.schupf[seat]!.cards);
      case PlayTurnAction(:final inputWish):
        log.addPlay(
          seat,
          // The engine's copy of the play carries the Phoenix's value.
          state.lastPlayedTurn!.cards,
          wish: inputWish,
          outOfTurn: turn != seat,
        );
      case PassAction():
        log.addPass(seat);
      case GiveDragonAction():
        log.addDragonGift(
          seat,
          toLeft: state.lastDragonGiveTo == (seat + 1) % 4,
        );
      default:
        // Acknowledgements and confirmations change nothing worth keeping.
        return;
    }
    if (phase == GamePhase.grandTichu && state.phase == GamePhase.schupf) {
      for (var s = 0; s < 4; s++) {
        log.fullHands[s].addAll(state.hands[s]);
      }
    }
    final score = state.score;
    if (score.roundComplete) {
      log
        ..teamOnePoints = score.teamOneRound
        ..teamTwoPoints = score.teamTwoRound;
      record
        ..teamOneTotal = score.teamOneTotal
        ..teamTwoTotal = score.teamTwoTotal
        ..complete = score.gameComplete
        ..winningTeam = score.winningTeam;
    }
    _changed(record);
  }

  /// Stops [watchRecord] streams of [gameId] and drops the in-memory record
  /// (the stored copy is kept).
  Future<void> forget(String gameId) async {
    await flush(gameId);
    _records.remove(gameId);
    _saves.remove(gameId);
    await _controllers.remove(gameId)?.close();
  }

  void _changed(GameRecord record) {
    record.updatedAt = DateTime.now().toUtc();
    _controllers[record.id]?.add(record);
    final store = this.store;
    if (store == null) return;
    _saves
        .putIfAbsent(record.id, _SaveQueue.new)
        .schedule(
          () => store.save(record),
          (error) => onSaved?.call(record.id, error),
        );
  }
}

/// Runs saves one after another, coalescing saves requested meanwhile.
class _SaveQueue {
  Future<void> _tail = Future<void>.value();
  bool _queued = false;

  Future<void> get idle => _tail;

  void schedule(
    Future<void> Function() save,
    void Function(Object? error) done,
  ) {
    if (_queued) return;
    _queued = true;
    _tail = _tail.then((_) async {
      _queued = false;
      Object? failure;
      try {
        await save();
        // A failing store must never break the game.
      } on Exception catch (error) {
        failure = error;
      }
      done(failure);
    });
  }
}
