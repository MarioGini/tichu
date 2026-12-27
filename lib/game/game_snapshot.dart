import 'package:meta/meta.dart';
import 'package:tichu/game/engine_state.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/round_log.dart';
import 'package:tichu/game/scoring/score_data.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/full_deck.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/utils/bomb_utils.dart';

/// What a bot decides from: the whole table, by seat. It holds everyone's
/// cards; agents must only read what their player is entitled to see.
class GameSnapshot {
  final String gameId;
  final List<GamePlayer> players;
  final List<List<Card>> hands;
  final DeckState deck;
  final int trickPoints;
  final int currentSeat;
  final int consecutivePasses;
  final int? lastPlayedBy;
  final TichuTurn? lastPlayedTurn;
  final int? lastDragonGiveBy;
  final int? lastDragonGiveTo;
  final int? pendingDragonGiveBy;

  /// The bot's move that waits to be confirmed.
  final int? pendingOpponentSeat;
  final List<Card> pendingOpponentCards;
  final bool pendingOpponentPass;
  final bool opponentAwaitingConfirmation;
  final ScoreState scoreState;
  final GamePhase phase;
  final List<bool> hasPlayed;
  final List<bool?> grandTichuDecisions;

  /// This round's schupf choices, so a bot can see what it was passed.
  final List<SchupfAction?> schupf;
  final List<bool> schupfUnread;

  /// Every play and pass of the current round, in order (public record);
  /// empty when it is not known.
  final List<RoundLogEntry> roundLog;

  const GameSnapshot({
    required this.gameId,
    required this.players,
    required this.hands,
    required this.deck,
    required this.currentSeat,
    required this.phase,
    this.trickPoints = 0,
    this.consecutivePasses = 0,
    this.lastPlayedBy,
    this.lastPlayedTurn,
    this.lastDragonGiveBy,
    this.lastDragonGiveTo,
    this.pendingDragonGiveBy,
    this.pendingOpponentSeat,
    this.pendingOpponentCards = const [],
    this.pendingOpponentPass = false,
    this.opponentAwaitingConfirmation = false,
    this.scoreState = const ScoreState(),
    this.hasPlayed = const [false, false, false, false],
    this.grandTichuDecisions = const [null, null, null, null],
    this.schupf = const [null, null, null, null],
    this.schupfUnread = const [false, false, false, false],
    this.roundLog = const [],
  });

  /// The table of [state], whose lists it shares: it holds until the next
  /// action. For a snapshot that outlives it, pass a copy of the state.
  GameSnapshot.of(
    GameEngineState state, {
    this.pendingOpponentSeat,
    this.pendingOpponentCards = const [],
    this.pendingOpponentPass = false,
    this.opponentAwaitingConfirmation = false,
  }) : gameId = state.gameId,
       players = state.players,
       hands = state.hands,
       deck = state.deck,
       // Nobody has won a Dragon trick until it is given away.
       trickPoints = state.pendingDragonGiveBy == null
           ? pointsForCards(state.trickCards)
           : 0,
       currentSeat = state.currentSeat,
       consecutivePasses = state.consecutivePasses,
       lastPlayedBy = state.lastPlayedBy,
       lastPlayedTurn = state.lastPlayedTurn,
       lastDragonGiveBy = state.lastDragonGiveBy,
       lastDragonGiveTo = state.lastDragonGiveTo,
       pendingDragonGiveBy = state.pendingDragonGiveBy,
       scoreState = state.score,
       phase = state.phase,
       hasPlayed = state.hasPlayed,
       grandTichuDecisions = state.grandTichuDecisions,
       schupf = state.schupf,
       schupfUnread = state.schupfUnread,
       roundLog = state.roundLog;

  /// The seat winning the current trick, null without one.
  int? get trickWinner => deck.isLead ? null : lastPlayedBy;

  /// Whether [seat] may still call Tichu: no call and no card played yet.
  bool canCallTichu(int seat) =>
      !hasPlayed[seat] && scoreState.tichuCalls[seat] == TichuCall.none;

  /// This table as the player at [seat] sees it: own hand, card counts for
  /// the others.
  PlayerSnapshot viewOf(int seat) {
    final hand = hands[seat];
    final hasBomb = hasBombInHand(hand);
    String? id(int? seat) => seat == null ? null : players[seat].id;
    return PlayerSnapshot(
      gameId: gameId,
      players: players,
      hand: [...hand],
      opponentCardCounts: {
        for (var s = 0; s < 4; s++)
          if (s != seat) players[s].id: hands[s].length,
      },
      deck: deck,
      trickPoints: trickPoints,
      currentPlayerId: players[currentSeat].id,
      consecutivePasses: consecutivePasses,
      lastPlayedBy: id(lastPlayedBy),
      lastPlayedTurn: lastPlayedTurn,
      lastDragonGiveBy: id(lastDragonGiveBy),
      lastDragonGiveTo: id(lastDragonGiveTo),
      pendingDragonGiveBy: id(pendingDragonGiveBy),
      pendingDragonGiveTargets: [
        if (pendingDragonGiveBy case final winner?)
          for (final player in players)
            if (player.seat.isEven != winner.isEven) player.id,
      ],
      pendingOpponentPlayerId: id(pendingOpponentSeat),
      pendingOpponentCards: pendingOpponentCards,
      pendingOpponentPass: pendingOpponentPass,
      scoreState: scoreState,
      opponentAwaitingConfirmation: opponentAwaitingConfirmation,
      phase: phase,
      canCallTichu: canCallTichu(seat),
      hasBombInHand: hasBomb,
      canBomb:
          hasBomb &&
          phase == GamePhase.play &&
          pendingDragonGiveBy != seat &&
          (currentSeat == seat || !deck.isLead),
      grandTichuDecisions: {
        for (final (s, call) in grandTichuDecisions.indexed)
          players[s].id: ?call,
      },
      schupfCompletedPlayers: [
        if (phase == GamePhase.schupf)
          for (var s = 0; s < 4; s++)
            if (schupf[s] != null) players[s].id,
      ],
      schupfReceipts: schupfUnread[seat] ? _receiptsOf(seat) : const [],
      playedCards: phase == GamePhase.play ? _playedCards() : const [],
      cardUnderPhoenix: _cardUnderPhoenix(),
    );
  }

  /// The cards passed to [seat], from the first giver by seat on.
  List<SchupfReceipt> _receiptsOf(int seat) => [
    for (var giver = 0; giver < 4; giver++)
      if (giver != seat)
        SchupfReceipt(
          card: schupf[giver]!.cards[(seat - giver) % 4 - 1],
          fromPlayerId: players[giver].id,
          direction: SchupfDirection.values[(giver - seat) % 4 - 1],
        ),
  ];

  /// See [PlayerSnapshot.cardUnderPhoenix].
  Card? _cardUnderPhoenix() {
    final top = deck.turn;
    if (top.type != TurnType.single ||
        top.cards.first.face != CardFace.phoenix) {
      return null;
    }
    final plays = [
      for (final entry in roundLog)
        if (!entry.isPass) entry,
    ];
    // A led Phoenix answered no single; what was played before it belongs to
    // an earlier trick.
    if (plays.length < 2 || plays.last.trickType != TurnType.single) {
      return null;
    }
    return plays[plays.length - 2].cards.single;
  }

  /// The cards no player holds: in the play phase, those played this round.
  List<Card> _playedCards() {
    final held = {
      for (final hand in hands)
        for (final card in hand) (card.face, card.color),
    };
    return [
      for (final card in fullDeck)
        if (!held.contains((card.face, card.color))) card,
    ];
  }
}

/// Client-facing snapshot that only exposes the requesting player's hand.
@immutable
class PlayerSnapshot {
  final String gameId;
  final List<GamePlayer> players;
  final List<Card> hand;
  final Map<String, int> opponentCardCounts;
  final DeckState deck;
  final int trickPoints;
  final String currentPlayerId;
  final int consecutivePasses;
  final String? lastPlayedBy;
  final TichuTurn? lastPlayedTurn;
  final String? lastDragonGiveBy;
  final String? lastDragonGiveTo;
  final String? pendingDragonGiveBy;
  final List<String> pendingDragonGiveTargets;
  final String? pendingOpponentPlayerId;
  final List<Card> pendingOpponentCards;
  final bool pendingOpponentPass;
  final ScoreState scoreState;
  final bool opponentAwaitingConfirmation;
  final GamePhase phase;
  final bool canCallTichu;
  final bool hasBombInHand;
  final bool canBomb;
  final Map<String, bool> grandTichuDecisions;
  final List<String> schupfCompletedPlayers;
  final List<SchupfReceipt> schupfReceipts;

  /// Cards played so far this round, which every player has seen: empty
  /// before the play phase, null when the sender does not track them (an
  /// older server).
  final List<Card>? playedCards;

  /// The single under the Phoenix while a lone Phoenix is on top of the
  /// trick; null when the Phoenix was led, when anything else is on top, or
  /// when the sender does not track it (an older server).
  final Card? cardUnderPhoenix;

  /// The rank wished for, [CardFace.none] without a wish in force.
  CardFace get activeWish => deck.wish;

  /// The seat of the player with [id].
  int seatOf(String id) => players.indexWhere((player) => player.id == id);

  /// The player winning the current trick, null without one.
  String? get trickWinnerId => deck.isLead ? null : lastPlayedBy;

  const PlayerSnapshot({
    required this.gameId,
    required this.players,
    required this.hand,
    required this.opponentCardCounts,
    required this.deck,
    required this.trickPoints,
    required this.currentPlayerId,
    required this.consecutivePasses,
    required this.lastPlayedBy,
    required this.lastPlayedTurn,
    required this.lastDragonGiveBy,
    required this.lastDragonGiveTo,
    required this.pendingDragonGiveBy,
    required this.pendingDragonGiveTargets,
    required this.pendingOpponentPlayerId,
    required this.pendingOpponentCards,
    required this.pendingOpponentPass,
    required this.scoreState,
    required this.opponentAwaitingConfirmation,
    required this.phase,
    this.canCallTichu = false,
    this.hasBombInHand = false,
    this.canBomb = false,
    required this.grandTichuDecisions,
    required this.schupfCompletedPlayers,
    required this.schupfReceipts,
    this.playedCards,
    this.cardUnderPhoenix,
  });

  /// This table with [playerId] about to play [cards]: shown at their seat,
  /// as a bot's move is before it is confirmed.
  PlayerSnapshot withPendingPlay(String playerId, List<Card> cards) =>
      PlayerSnapshot(
        gameId: gameId,
        players: players,
        hand: hand,
        opponentCardCounts: opponentCardCounts,
        deck: deck,
        trickPoints: trickPoints,
        currentPlayerId: playerId,
        consecutivePasses: consecutivePasses,
        lastPlayedBy: lastPlayedBy,
        lastPlayedTurn: lastPlayedTurn,
        lastDragonGiveBy: lastDragonGiveBy,
        lastDragonGiveTo: lastDragonGiveTo,
        pendingDragonGiveBy: pendingDragonGiveBy,
        pendingDragonGiveTargets: pendingDragonGiveTargets,
        pendingOpponentPlayerId: playerId,
        pendingOpponentCards: cards,
        pendingOpponentPass: false,
        scoreState: scoreState,
        opponentAwaitingConfirmation: false,
        phase: phase,
        canCallTichu: canCallTichu,
        hasBombInHand: hasBombInHand,
        canBomb: canBomb,
        grandTichuDecisions: grandTichuDecisions,
        schupfCompletedPlayers: schupfCompletedPlayers,
        schupfReceipts: schupfReceipts,
        playedCards: playedCards,
        cardUnderPhoenix: cardUnderPhoenix,
      );

  /// The play another person made between [previous] and this snapshot, or
  /// null when there is none (or more than one: views were lost).
  ({String playerId, List<Card> cards})? personsPlaySince(
    PlayerSnapshot previous,
  ) {
    final turn = lastPlayedTurn;
    if (turn == null ||
        phase != GamePhase.play ||
        previous.phase != GamePhase.play ||
        previous.scoreState.roundNumber != scoreState.roundNumber) {
      return null;
    }
    final played = {
      for (final MapEntry(key: id, value: count) in opponentCardCounts.entries)
        if ((previous.opponentCardCounts[id] ?? count) - count case final n
            when n > 0)
          id: n,
    };
    if (played.length != 1 || played.values.single != turn.cards.length) {
      return null;
    }
    final playerId = played.keys.single;
    final isPerson = players.any(
      (player) => player.id == playerId && player.type == PlayerType.human,
    );
    return isPerson ? (playerId: playerId, cards: turn.cards) : null;
  }
}
