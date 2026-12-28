import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_exceptions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/record/round_log.dart';
import 'package:tichu/game/turn/full_deck.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';

final List<Card> _cardsByIndex = [...fullDeck]
  ..sort((a, b) => cardIndex(a) - cardIndex(b));

/// Replays a stored game (format 3: one [RoundLog] string per round in
/// [rounds]) in [engine] and returns the engine state.
///
/// [players] are the record's players (any order; their seats count).
/// With [before], the replay stops just before that action, numbered from
/// 1 over all rounds as `tool/game_record.dart` prints them (`#208`): the
/// state is the decision the player of that action faced. Without it the
/// whole record is replayed; a [before] past its end throws [RangeError].
///
/// Grand Tichu decisions of players that did not call, and schupf
/// receipts, are not in the log; they are answered here. A last round
/// stored before its full deal (see [cardsDealtPerSeat]) is replayed up to
/// its Grand Tichu decisions: the logged calls are made, the seats deciding
/// before a caller decline, the rest stay pending. Its last six cards are
/// unknown (none are reserved), so that state is for looking at, not for
/// playing on. Throws
/// [IllegalActionException] when the log does not fit the engine's rules
/// and [FormatException] when it is malformed.
GameEngineState replayGameRecord({
  required GameEngine engine,
  required List<GamePlayer> players,
  required List<String> rounds,
  String gameId = 'replay',
  int targetScore = 1000,
  int? before,
}) {
  final state = engine.createGame(
    gameId: gameId,
    players: players,
    targetScore: targetScore,
  );
  final names = [for (final p in state.players) p.name];
  var seq = 0;
  for (var r = 0; r < rounds.length; r++) {
    if (r > 0) engine.startNewRound(state);
    final dealt = dealtHands(rounds[r]);
    for (var seat = 0; seat < 4; seat++) {
      final cards = [for (final i in dealt[seat]) _cardsByIndex[i]];
      state.hands[seat] = Hand(cards.take(8));
      state.reserved[seat] = Hand(cards.skip(8));
    }
    final steps = replayRoundLog(rounds[r], names);
    if (dealt.first.length < 14) {
      if (r != rounds.length - 1) {
        throw FormatException('round ${r + 1} is not fully dealt');
      }
      // Nothing past the Grand Tichu calls was stored.
      for (final step in steps) {
        if (++seq == before) return state;
        _callGrandTichu(engine, state, step.seat, step.text);
      }
      break;
    }
    final grand = {
      for (final s in steps)
        if (s.kind == RoundLogKind.grandTichu) s.seat,
    };
    for (final step in steps) {
      seq++;
      if (step.kind == RoundLogKind.grandTichu) {
        // Answered with the other Grand Tichu decisions.
        if (seq == before) return state;
        continue;
      }
      _answerUnlogged(engine, state, grand);
      if (seq == before) return state;
      engine.applyAction(state, _action(step, state.players));
    }
    _answerUnlogged(engine, state, grand);
  }
  if (before != null) {
    throw RangeError.range(before, 1, seq, 'before', 'no such action');
  }
  return state;
}

/// Makes [caller]'s logged Grand Tichu call in a round stored before its
/// full deal. The decisions go in turn order, so the seats before
/// [caller] did not call (a call would be logged).
void _callGrandTichu(
  GameEngine engine,
  GameEngineState state,
  int caller,
  String text,
) {
  while (true) {
    final request = AgentDecisions.next(state);
    if (request?.decision != Decision.grandTichu) {
      throw FormatException('no Grand Tichu decision left for: $text');
    }
    final id = state.players[request!.seat].id;
    final call = request.seat == caller;
    engine.applyAction(
      state,
      GrandTichuDecisionAction(playerId: id, call: call),
    );
    if (call) return;
  }
}

/// Answers the pending decisions the log does not hold: Grand Tichu
/// decisions (a call for the players in [grand]) and schupf receipts.
void _answerUnlogged(GameEngine engine, GameEngineState state, Set<int> grand) {
  while (true) {
    final request = AgentDecisions.next(state);
    if (request == null) return;
    final (:decision, :seat) = request;
    final id = state.players[seat].id;
    switch (decision) {
      case Decision.grandTichu:
        engine.applyAction(
          state,
          GrandTichuDecisionAction(playerId: id, call: grand.contains(seat)),
        );
      case Decision.schupfReceipt:
        engine.applyAction(state, AcknowledgeSchupfAction(playerId: id));
      case Decision.preSchupfTichu ||
          Decision.schupf ||
          Decision.dragonGive ||
          Decision.turn:
        return;
    }
  }
}

GameAction _action(RoundLogStep step, List<GamePlayer> bySeat) {
  final id = bySeat[step.seat].id;
  Card card(int i) => _cardsByIndex[i];
  return switch (step.kind) {
    RoundLogKind.grandTichu => GrandTichuDecisionAction(
      playerId: id,
      call: true,
    ),
    RoundLogKind.tichu => CallTichuAction(playerId: id),
    RoundLogKind.schupf => SchupfAction(
      playerId: id,
      toLeft: card(step.cards[0]),
      toPartner: card(step.cards[1]),
      toRight: card(step.cards[2]),
    ),
    RoundLogKind.pass => PassAction(playerId: id),
    RoundLogKind.dragonGift => GiveDragonAction(
      playerId: id,
      targetPlayerId: bySeat[step.target!].id,
    ),
    RoundLogKind.play => PlayTurnAction(
      playerId: id,
      cards: [
        for (final i in step.cards)
          switch ((card(i).face, step.phoenixAs)) {
            (CardFace.phoenix, final CardFace rank) => Card.phoenix(
              Card.getValue(rank),
            ),
            _ => card(i),
          },
      ],
      inputWish: step.wish,
    ),
  };
}
