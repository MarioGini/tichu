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
    if (state.score.gameComplete) {
      throw const IllegalActionException(
        'Game has ended. Start a new game to play again.',
      );
    }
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
    if (state.schupfUnread[seat] &&
        state.players[seat].type == PlayerType.human) {
      throw const IllegalActionException(
        'Accept schupf before continuing play.',
      );
    }
    if (state.score.roundComplete) {
      throw const IllegalActionException(
        'Round has ended. Start a new round to continue.',
      );
    }
    switch (state.phase) {
      case GamePhase.grandTichu:
        _decideGrandTichu(state, seat, action);
      case GamePhase.schupf:
        switch (action) {
          case SchupfAction():
            _schupf(state, seat, action);
          case CallTichuAction():
            _callTichu(state, seat);
          default:
            throw const IllegalActionException(
              'Schupfen required before play.',
            );
        }
      case GamePhase.play:
        _act(state, seat, action);
    }
  }

  /// Tichu may be called at any time before the player's first card, not
  /// only on their own turn.
  void _callTichu(GameEngineState state, int seat) {
    if (!state.canCallTichu(seat)) {
      throw const IllegalActionException(
        'Tichu can only be called before playing your first card.',
      );
    }
    state.score = state.score.withCall(seat, TichuCall.tichu);
  }

  void _decideGrandTichu(GameEngineState state, int seat, GameAction action) {
    if (seat != state.currentSeat) {
      throw const IllegalActionException(
        'Grand tichu decisions must be made in turn order.',
      );
    }
    var grand = false;
    switch (action) {
      case GrandTichuDecisionAction(:final call):
        // One Grand Tichu per team.
        final partner = state.score.tichuCalls[(seat + 2) % 4];
        grand = call && partner != TichuCall.grandTichu;
      case CallTichuAction():
        _callTichu(state, seat);
      default:
        throw const IllegalActionException(
          'Grand tichu decision required before play.',
        );
    }
    if (grand) state.score = state.score.withCall(seat, TichuCall.grandTichu);
    state.grandTichuDecisions[seat] = grand;
    if (state.grandTichuDecisions.contains(null)) {
      state.currentSeat = (seat + 1) % 4;
      return;
    }
    for (var s = 0; s < 4; s++) {
      state.hands[s] = state.hands[s].plus(state.reserved[s]);
      state.reserved[s] = Hand.empty;
    }
    state.phase = GamePhase.schupf;
  }

  void _schupf(GameEngineState state, int seat, SchupfAction action) {
    if (state.schupf[seat] != null) return;
    _without(state.hands[seat], action.cards);
    state.schupf[seat] = action;
    if (state.schupf.contains(null)) return;

    for (var s = 0; s < 4; s++) {
      state.hands[s] = state.hands[s].minus(state.schupf[s]!.cards).plus([
        for (var i = 1; i < 4; i++) state.schupf[(s - i) % 4]!.cards[i - 1],
      ]);
    }
    state.schupfUnread.fillRange(0, 4, true);
    state.phase = GamePhase.play;
    state.currentSeat = state.hands.indexWhere(
      (hand) => hand.holds(CardFace.mahJong),
    );
  }

  void _act(GameEngineState state, int seat, GameAction action) {
    if (action is CallTichuAction) return _callTichu(state, seat);
    if (state.pendingDragonGiveBy case final winner?) {
      if (action is! GiveDragonAction || seat != winner) {
        throw const IllegalActionException(
          'Dragon give required before continuing play.',
        );
      }
      return _giveDragon(state, seat, state.seatOf(action.targetPlayerId));
    }
    switch (action) {
      case PlayTurnAction():
        _play(state, seat, action);
      case PassAction():
        _pass(state, seat);
      default:
        throw const IllegalActionException('Play or pass.');
    }
  }

  /// [hand] without [cards], which it must hold.
  static Hand _without(Hand hand, List<Card> cards) {
    final rest = hand.minus(cards);
    if (rest.length != hand.length - cards.length) {
      throw const IllegalActionException('The cards are not in hand.');
    }
    return rest;
  }

  void _play(GameEngineState state, int seat, PlayTurnAction action) {
    final hand = state.hands[seat];
    final rest = _without(hand, action.cards);
    final turn = legalTurn(state.deck, action.cards, hand);
    if (turn == null) throw const IllegalActionException('Invalid turn.');
    // Out of turn only a bomb, on a trick.
    if (seat != state.currentSeat &&
        (turn.type != TurnType.bomb || state.deck.isLead)) {
      throw const IllegalActionException("Not this player's turn.");
    }
    final wishes = action.inputWish != CardFace.none;
    if (wishes &&
        !(action.inputWish.isRank && holdsFace(turn.cards, CardFace.mahJong))) {
      throw const IllegalActionException(
        'Only the Mah Jong wishes, and only for a rank.',
      );
    }

    _log(state, seat, List.unmodifiable(inOrder(action.cards)));
    state.hands[seat] = rest;
    state.hasPlayed[seat] = true;
    state.lastPlayedTurn = turn;
    state.consecutivePasses = 0;
    if (rest.isEmpty) state.score = state.score.withFinished(seat);

    final wish = wishes
        ? action.inputWish
        : holdsFace(turn.cards, state.deck.wish)
        ? CardFace.none
        : state.deck.wish;
    if (turn.type == TurnType.dog) {
      state.deck = DeckState.empty(wish);
      state.lastPlayedBy = null;
      state.currentSeat = _leader(state, (seat + 2) % 4);
    } else {
      state.deck = DeckState(turn, wish);
      state.lastPlayedBy = seat;
      state.trickCards.addAll(action.cards);
      state.currentSeat = state.seatAfter(seat);
    }
    if (rest.isEmpty) _endRoundIfOver(state);
  }

  void _pass(GameEngineState state, int seat) {
    if (seat != state.currentSeat) {
      throw const IllegalActionException("Not this player's turn.");
    }
    if (state.deck.isLead) {
      throw const IllegalActionException('Cannot pass on an empty trick.');
    }
    if (mustPlayWish(state.deck, state.hands[seat])) {
      throw const IllegalActionException(
        'Wish must be fulfilled when possible.',
      );
    }
    _log(state, seat, const []);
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
    if (top.type == TurnType.single && holdsFace(top.cards, CardFace.dragon)) {
      state.pendingDragonGiveBy = winner;
      return;
    }
    _takeTrick(state, winner);
    state.lastDragonGiveBy = null;
    state.lastDragonGiveTo = null;
  }

  static void _takeTrick(GameEngineState state, int seat) {
    state.score = state.score.withTrick(seat, pointsForCards(state.trickCards));
    state.trickCards.clear();
  }

  void _giveDragon(GameEngineState state, int seat, int target) {
    if (target.isEven == seat.isEven) {
      throw const IllegalActionException(
        'Dragon trick must be given to an opponent.',
      );
    }
    _takeTrick(state, target);
    state.lastDragonGiveBy = seat;
    state.lastDragonGiveTo = target;
    state.pendingDragonGiveBy = null;
    _endRoundIfOver(state);
  }

  /// Ends the round when partners went out first and second, or when only
  /// one player has cards left (after a Dragon trick is given away).
  static void _endRoundIfOver(GameEngineState state) {
    final order = state.score.finishOrder;
    final doubleWin = order.length == 2 && order[0].isEven == order[1].isEven;
    if (doubleWin) {
      state.trickCards.clear();
    } else if (order.length < 3) {
      return;
    } else if (state.trickCards.isNotEmpty) {
      _awardTrick(state);
      if (state.pendingDragonGiveBy != null) return;
    }
    state.score = state.score.withRoundEnd(state.hands);
  }

  /// Records a play or pass with the trick it answered.
  static void _log(GameEngineState state, int seat, List<Card> cards) {
    final deck = state.deck;
    state.roundLog.add(
      RoundLogEntry(
        seat: seat,
        cards: cards,
        trickType: deck.turn.type,
        trickValue: deck.turn.value,
        trickWinner: deck.isLead ? null : state.lastPlayedBy,
        wish: deck.wish,
      ),
    );
  }
}
