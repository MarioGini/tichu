import 'dart:math';

import 'package:tichu/game/engine_state.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_exceptions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/round_log.dart';
import 'package:tichu/game/scoring/score_data.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/full_deck.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/rules.dart';
import 'package:tichu/game/turn/tichu_data.dart';

export 'engine_state.dart';

/// The rules of the game: deals, and applies the players' actions to a
/// [GameEngineState]. An action the rules do not allow throws
/// [IllegalActionException] and changes nothing.
class GameEngine {
  GameEngine({Random? random}) : _random = random ?? Random();

  final Random _random;

  /// A new game with its first round dealt; [players] in any order.
  GameEngineState createGame({
    required String gameId,
    required List<GamePlayer> players,
    int targetScore = 1000,
  }) {
    if (players.length != 4) {
      throw ArgumentError.value(players.length, 'players', 'not 4');
    }
    return _deal(
      gameId,
      [...players]..sort((a, b) => a.seat - b.seat),
      ScoreState(targetScore: targetScore),
    );
  }

  /// Deals the next round of [state].
  void startNewRound(GameEngineState state) {
    _refuseIf(
      state.score.gameComplete,
      'Game has ended. Start a new game to play again.',
    );
    state.copyFrom(_deal(state.gameId, state.players, state.score.newRound()));
  }

  GameEngineState _deal(
    String gameId,
    List<GamePlayer> players,
    ScoreState score,
  ) {
    final deck = [...fullDeck]..shuffle(_random);
    return GameEngineState(
      gameId: gameId,
      players: players,
      hands: [
        for (var seat = 0; seat < 4; seat++)
          Hand(deck.sublist(seat * 14, seat * 14 + 8)),
      ],
      reserved: [
        for (var seat = 0; seat < 4; seat++)
          Hand(deck.sublist(seat * 14 + 8, seat * 14 + 14)),
      ],
      score: score,
      phase: GamePhase.grandTichu,
    );
  }

  void applyAction(GameEngineState state, GameAction action) {
    if (action is ConfirmOpponentTurnAction) return;
    final seat = state.seatOf(action.playerId);
    if (action is AcknowledgeSchupfAction) {
      state.schupfUnread[seat] = false;
      return;
    }
    _refuseIf(
      state.schupfUnread[seat] && state.players[seat].type == PlayerType.human,
      'Accept schupf before continuing play.',
    );
    _refuseIf(
      state.score.roundComplete,
      'Round has ended. Start a new round to continue.',
    );
    switch ((state.phase, action)) {
      case (GamePhase.grandTichu, _):
        _decideGrandTichu(state, seat, action);
      case (_, CallTichuAction()):
        _callTichu(state, seat);
      case (GamePhase.schupf, final SchupfAction schupf):
        _schupf(state, seat, schupf);
      case (GamePhase.schupf, _):
        _refuse('Schupfen required before play.');
      case (_, GiveDragonAction(:final targetPlayerId))
          when state.pendingDragonGiveBy == seat:
        _giveDragon(state, seat, state.seatOf(targetPlayerId));
      case _ when state.pendingDragonGiveBy != null:
        _refuse('Dragon give required before continuing play.');
      case (_, final PlayTurnAction play):
        _play(state, seat, play);
      case (_, PassAction()):
        _pass(state, seat);
      case _:
        _refuse('Play or pass.');
    }
  }

  /// Tichu may be called at any time before the player's first card, not
  /// only on their own turn.
  void _callTichu(GameEngineState state, int seat) {
    _refuseIf(
      !state.canCallTichu(seat),
      'Tichu can only be called before playing your first card.',
    );
    state.score = state.score.withCall(seat, TichuCall.tichu);
  }

  void _decideGrandTichu(GameEngineState state, int seat, GameAction action) {
    _refuseIf(
      seat != state.currentSeat,
      'Grand tichu decisions must be made in turn order.',
    );
    var grand = false;
    switch (action) {
      case GrandTichuDecisionAction(:final call):
        // One Grand Tichu per team.
        final partner = state.score.tichuCalls[(seat + 2) % 4];
        grand = call && partner != TichuCall.grandTichu;
      case CallTichuAction():
        _callTichu(state, seat);
      default:
        _refuse('Grand tichu decision required before play.');
    }
    if (grand) state.score = state.score.withCall(seat, TichuCall.grandTichu);
    state.grandTichuDecisions[seat] = grand;
    if (state.grandTichuDecisions.contains(null)) {
      state.currentSeat = (seat + 1) % 4;
      return;
    }
    for (var s = 0; s < 4; s++) {
      state.hands[s] = state.hands[s] | state.reserved[s];
      state.reserved[s] = Hand.empty;
    }
    state.phase = GamePhase.schupf;
  }

  void _schupf(GameEngineState state, int seat, SchupfAction action) {
    if (state.schupf[seat] != null) return;
    final passed = Hand(action.cards);
    _refuseIf(
      passed.length != 3 || !state.hands[seat].containsAll(passed),
      'The cards are not in hand.',
    );
    state.schupf[seat] = action;
    if (state.schupf.contains(null)) return;

    for (var s = 0; s < 4; s++) {
      state.hands[s] =
          state.hands[s] - Hand(state.schupf[s]!.cards) |
          Hand([
            for (var i = 1; i < 4; i++) state.schupf[(s - i) % 4]!.cards[i - 1],
          ]);
    }
    state.schupfUnread.fillRange(0, 4, true);
    state.phase = GamePhase.play;
    state.currentSeat = state.hands.indexWhere(
      (hand) => hand.holds(CardFace.mahJong),
    );
  }

  void _play(GameEngineState state, int seat, PlayTurnAction action) {
    final hand = state.hands[seat];
    final turn = legalTurn(state.deck, action.turn, hand);
    if (turn == null) _refuse('Invalid turn.');
    // Out of turn only a bomb, on a trick.
    _refuseIf(
      seat != state.currentSeat &&
          (turn.type != TurnType.bomb || state.deck.isLead),
      "Not this player's turn.",
    );
    final wishes = action.inputWish != CardFace.none;
    _refuseIf(
      wishes && !(action.inputWish.isRank && turn.hand.hasMahJong),
      'Only the Mah Jong wishes, and only for a rank.',
    );

    _log(state, seat, turn);
    final rest = hand - turn.hand;
    state.hands[seat] = rest;
    state.hasPlayed[seat] = true;
    state.lastPlayedTurn = turn;
    state.consecutivePasses = 0;
    if (rest.isEmpty) state.score = state.score.withFinished(seat);

    final wish = wishes
        ? action.inputWish
        : turn.hand.holds(state.deck.wish)
        ? CardFace.none
        : state.deck.wish;
    if (turn.type == TurnType.dog) {
      state.deck = DeckState.empty(wish);
      state.lastPlayedBy = null;
      state.currentSeat = _leader(state, (seat + 2) % 4);
    } else {
      state.deck = DeckState(turn, wish);
      state.lastPlayedBy = seat;
      state.trickPoints += pointsForCards(turn.hand);
      state.currentSeat = state.seatAfter(seat);
    }
    if (rest.isEmpty) _endRoundIfOver(state);
  }

  void _pass(GameEngineState state, int seat) {
    _refuseIf(seat != state.currentSeat, "Not this player's turn.");
    _refuseIf(state.deck.isLead, 'Cannot pass on an empty trick.');
    _refuseIf(
      mustPlayWish(state.deck, state.hands[seat]),
      'Wish must be fulfilled when possible.',
    );
    _log(state, seat, TichuTurn.invalid);
    state.consecutivePasses++;
    state.currentSeat = state.seatAfter(seat);
    // Back at the trick's winner, or past them when they are out.
    if (state.currentSeat != _leader(state, state.lastPlayedBy!)) return;
    state.deck = DeckState.empty(state.deck.wish);
    state.consecutivePasses = 0;
    _awardTrick(state);
  }

  /// Who leads when [seat] would: the next player when they are out.
  static int _leader(GameEngineState state, int seat) =>
      state.hands[seat].isNotEmpty ? seat : state.seatAfter(seat);

  /// The trick goes to the player who made its top play, unless that is the
  /// Dragon: they give it to an opponent first.
  static void _awardTrick(GameEngineState state) {
    final winner = state.lastPlayedBy!;
    final top = state.lastPlayedTurn!;
    if (top.type == TurnType.single && top.hand.hasDragon) {
      state.pendingDragonGiveBy = winner;
      return;
    }
    _takeTrick(state, winner);
    state.lastDragonGiveBy = null;
    state.lastDragonGiveTo = null;
  }

  static void _takeTrick(GameEngineState state, int seat) {
    state.score = state.score.withTrick(seat, state.trickPoints);
    state.trickPoints = 0;
  }

  void _giveDragon(GameEngineState state, int seat, int target) {
    _refuseIf(
      target.isEven == seat.isEven,
      'Dragon trick must be given to an opponent.',
    );
    _takeTrick(state, target);
    state.lastDragonGiveBy = seat;
    state.lastDragonGiveTo = target;
    state.pendingDragonGiveBy = null;
    if (state.score.finishOrder.length == 3) _endRound(state);
  }

  /// Ends the round when partners went out first and second, or when only
  /// one player has cards left (after a Dragon trick is given away).
  static void _endRoundIfOver(GameEngineState state) {
    final order = state.score.finishOrder;
    if (order.length == 2 && order[0].isEven == order[1].isEven) {
      state.trickPoints = 0;
    } else if (order.length < 3) {
      return;
    } else if (!state.deck.isLead) {
      _awardTrick(state);
      if (state.pendingDragonGiveBy != null) return;
    }
    _endRound(state);
  }

  static void _endRound(GameEngineState state) =>
      state.score = state.score.withRoundEnd(state.hands);

  /// Records a play or pass with the trick it answered.
  static void _log(GameEngineState state, int seat, TichuTurn turn) {
    final deck = state.deck;
    state.roundLog.add(
      RoundLogEntry(
        seat: seat,
        turn: turn,
        trick: deck.turn,
        trickWinner: deck.isLead ? null : state.lastPlayedBy,
        wish: deck.wish,
      ),
    );
  }
}

void _refuseIf(bool illegal, String why) {
  if (illegal) _refuse(why);
}

Never _refuse(String why) => throw IllegalActionException(why);
