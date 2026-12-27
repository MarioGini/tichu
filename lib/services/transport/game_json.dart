import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// The wire format of the game: what the table sends its players and they
/// send back. Players go by their id. Fields that apps of earlier versions
/// do not send are optional; those they need are still written.
typedef Json = Map<String, dynamic>;

/// The value of [values] named [name]; [FormatException] for an unknown
/// name (the JSON came from a client).
T enumByName<T extends Enum>(List<T> values, Object? name) => values.firstWhere(
  (value) => value.name == name,
  orElse: () => throw FormatException('Unknown $T: $name'),
);

/// The items of the JSON list [json] (none when it is absent).
List<T> listFromJson<T>(Object? json, T Function(Object? item) decode) => [
  for (final item in json as List? ?? const []) decode(item),
];

T? nullableFromJson<T>(Object? json, T Function(Object? json) decode) =>
    json == null ? null : decode(json);

String _string(Object? json) => json! as String;

// ── Cards ──────────────────────────────────────────────────────────────────

Json cardToJson(Card card) => {
  'face': card.face.name,
  'color': card.color.name,
  'value': card.value,
};

Card cardFromJson(Object? json) {
  final card = json! as Map;
  final face = enumByName(CardFace.values, card['face']);
  return face == CardFace.phoenix
      ? Card.phoenix((card['value'] as num).toDouble())
      : Card(face, enumByName(CardColor.values, card['color']));
}

List<Json> cardsToJson(List<Card> cards) => [
  for (final card in cards) cardToJson(card),
];

List<Card> cardsFromJson(Object? json) => listFromJson(json, cardFromJson);

Json turnToJson(TichuTurn turn) => {
  'type': turn.type.name,
  'cards': cardsToJson(turn.cards),
};

TichuTurn turnFromJson(Object? json) {
  final turn = json! as Map;
  return TichuTurn(
    enumByName(TurnType.values, turn['type']),
    cardsFromJson(turn['cards']),
  );
}

DeckState deckFromJson(Object? json) {
  final deck = json! as Map;
  return DeckState(
    turnFromJson(deck['turn']),
    enumByName(CardFace.values, deck['wish']),
  );
}

// ── Players and score ──────────────────────────────────────────────────────

Json playerToJson(GamePlayer player) => {
  'id': player.id,
  'name': player.name,
  'seat': player.seat,
  'type': player.type.name,
};

GamePlayer playerFromJson(Object? json) {
  final player = json! as Map;
  return GamePlayer(
    id: player['id'] as String,
    name: player['name'] as String,
    seat: (player['seat'] as num).toInt(),
    type: enumByName(PlayerType.values, player['type']),
  );
}

/// [score] of the game of [players] (by seat).
Json scoreToJson(ScoreState score, List<GamePlayer> players) {
  List<String> ids(List<int> seats) => [
    for (final seat in seats) players[seat].id,
  ];
  return {
    'roundNumber': score.roundNumber,
    'teamOneTotal': score.teamOneTotal,
    'teamTwoTotal': score.teamTwoTotal,
    'teamOneRound': score.teamOneRound,
    'teamTwoRound': score.teamTwoRound,
    'playerRoundPoints': {
      for (final (seat, points) in score.playerRoundPoints.indexed)
        players[seat].id: points,
    },
    'roundComplete': score.roundComplete,
    'targetScore': score.targetScore,
    'gameComplete': score.gameComplete,
    'winningTeam': score.winningTeam,
    'finishOrder': ids(score.finishOrder),
    'rounds': [
      for (final round in score.rounds)
        {
          'roundNumber': round.roundNumber,
          'teamOnePoints': round.teamOnePoints,
          'teamTwoPoints': round.teamTwoPoints,
          'teamOneCardPoints': round.teamOneCardPoints,
          'teamTwoCardPoints': round.teamTwoCardPoints,
          'teamOneBonusPoints': round.teamOneBonusPoints,
          'teamTwoBonusPoints': round.teamTwoBonusPoints,
          'finishOrder': ids(round.finishOrder),
          'roundEndType': round.roundEndType.name,
        },
    ],
    'tichuCalls': {
      for (final (seat, call) in score.tichuCalls.indexed)
        if (call != TichuCall.none) players[seat].id: call.name,
    },
  };
}

ScoreState scoreFromJson(Object? json, List<GamePlayer> players) {
  final score = json! as Map;
  int number(Map<Object?, Object?> from, String key) =>
      (from[key]! as num).toInt();
  List<int> seats(Object? ids) => listFromJson(
    ids,
    (id) => players.indexWhere((player) => player.id == id),
  );
  final points = score['playerRoundPoints'] as Map? ?? const {};
  final calls = score['tichuCalls'] as Map? ?? const {};
  return ScoreState(
    roundNumber: number(score, 'roundNumber'),
    teamOneTotal: number(score, 'teamOneTotal'),
    teamTwoTotal: number(score, 'teamTwoTotal'),
    teamOneRound: number(score, 'teamOneRound'),
    teamTwoRound: number(score, 'teamTwoRound'),
    playerRoundPoints: [
      for (final player in players) (points[player.id] as num? ?? 0).toInt(),
    ],
    roundComplete: score['roundComplete'] as bool? ?? false,
    targetScore: number(score, 'targetScore'),
    gameComplete: score['gameComplete'] as bool? ?? false,
    finishOrder: seats(score['finishOrder']),
    rounds: listFromJson(score['rounds'], (item) {
      final round = item! as Map;
      return RoundScore(
        roundNumber: number(round, 'roundNumber'),
        teamOnePoints: number(round, 'teamOnePoints'),
        teamTwoPoints: number(round, 'teamTwoPoints'),
        teamOneCardPoints: number(round, 'teamOneCardPoints'),
        teamTwoCardPoints: number(round, 'teamTwoCardPoints'),
        teamOneBonusPoints: number(round, 'teamOneBonusPoints'),
        teamTwoBonusPoints: number(round, 'teamTwoBonusPoints'),
        finishOrder: seats(round['finishOrder']),
        roundEndType: enumByName(RoundEndType.values, round['roundEndType']),
      );
    }),
    tichuCalls: [
      for (final player in players)
        enumByName(TichuCall.values, calls[player.id] ?? TichuCall.none.name),
    ],
  );
}

// ── A player's view ────────────────────────────────────────────────────────

Json playerSnapshotToJson(PlayerSnapshot view) => {
  'gameId': view.gameId,
  'players': [for (final player in view.players) playerToJson(player)],
  'hand': cardsToJson(view.hand),
  'opponentCardCounts': view.opponentCardCounts,
  'deck': {
    'turn': turnToJson(view.deck.turn),
    'wish': view.deck.wish.name,
    // Read by earlier versions.
    'currentWinner': view.trickWinnerId ?? '',
    'cardStack': const <Json>[],
  },
  'trickPoints': view.trickPoints,
  // Read by earlier versions.
  'activeWish': view.activeWish.name,
  'currentPlayerId': view.currentPlayerId,
  'consecutivePasses': view.consecutivePasses,
  'lastPlayedBy': view.lastPlayedBy,
  'lastPlayedTurn': nullableToJson(view.lastPlayedTurn, turnToJson),
  'lastDragonGiveBy': view.lastDragonGiveBy,
  'lastDragonGiveTo': view.lastDragonGiveTo,
  'pendingDragonGiveBy': view.pendingDragonGiveBy,
  'pendingDragonGiveTargets': view.pendingDragonGiveTargets,
  'pendingOpponentPlayerId': view.pendingOpponentPlayerId,
  'pendingOpponentCards': cardsToJson(view.pendingOpponentCards),
  'pendingOpponentPass': view.pendingOpponentPass,
  'scoreState': scoreToJson(view.scoreState, view.players),
  'opponentAwaitingConfirmation': view.opponentAwaitingConfirmation,
  'phase': view.phase.name,
  'canCallTichu': view.canCallTichu,
  'hasBombInHand': view.hasBombInHand,
  'canBomb': view.canBomb,
  'grandTichuDecisions': view.grandTichuDecisions,
  'schupfCompletedPlayers': view.schupfCompletedPlayers,
  'schupfReceipts': [
    for (final receipt in view.schupfReceipts)
      {
        'card': cardToJson(receipt.card),
        'fromPlayerId': receipt.fromPlayerId,
        'direction': receipt.direction.name,
      },
  ],
  'playedCards': ?nullableToJson(view.playedCards, cardsToJson),
  'cardUnderPhoenix': ?nullableToJson(view.cardUnderPhoenix, cardToJson),
};

Object? nullableToJson<T extends Object>(
  T? value,
  Object Function(T value) encode,
) => value == null ? null : encode(value);

PlayerSnapshot playerSnapshotFromJson(Object? json) {
  final view = json! as Map;
  final players = listFromJson(view['players'], playerFromJson);
  return PlayerSnapshot(
    gameId: view['gameId'] as String,
    players: players,
    hand: cardsFromJson(view['hand']),
    opponentCardCounts: {
      for (final MapEntry(:key, :value)
          in (view['opponentCardCounts'] as Map? ?? const {}).entries)
        key as String: (value as num).toInt(),
    },
    deck: deckFromJson(view['deck']),
    trickPoints: (view['trickPoints'] as num).toInt(),
    currentPlayerId: view['currentPlayerId'] as String,
    consecutivePasses: (view['consecutivePasses'] as num).toInt(),
    lastPlayedBy: view['lastPlayedBy'] as String?,
    lastPlayedTurn: nullableFromJson(view['lastPlayedTurn'], turnFromJson),
    lastDragonGiveBy: view['lastDragonGiveBy'] as String?,
    lastDragonGiveTo: view['lastDragonGiveTo'] as String?,
    pendingDragonGiveBy: view['pendingDragonGiveBy'] as String?,
    pendingDragonGiveTargets: listFromJson(
      view['pendingDragonGiveTargets'],
      _string,
    ),
    pendingOpponentPlayerId: view['pendingOpponentPlayerId'] as String?,
    pendingOpponentCards: cardsFromJson(view['pendingOpponentCards']),
    pendingOpponentPass: view['pendingOpponentPass'] as bool? ?? false,
    scoreState: scoreFromJson(view['scoreState'], players),
    opponentAwaitingConfirmation:
        view['opponentAwaitingConfirmation'] as bool? ?? false,
    phase: enumByName(GamePhase.values, view['phase']),
    canCallTichu: view['canCallTichu'] as bool? ?? false,
    hasBombInHand: view['hasBombInHand'] as bool? ?? false,
    canBomb: view['canBomb'] as bool? ?? false,
    grandTichuDecisions: {
      for (final MapEntry(:key, :value)
          in (view['grandTichuDecisions'] as Map? ?? const {}).entries)
        key as String: value as bool,
    },
    schupfCompletedPlayers: listFromJson(
      view['schupfCompletedPlayers'],
      _string,
    ),
    schupfReceipts: listFromJson(view['schupfReceipts'], (item) {
      final receipt = item! as Map;
      return SchupfReceipt(
        card: cardFromJson(receipt['card']),
        fromPlayerId: receipt['fromPlayerId'] as String,
        direction: enumByName(SchupfDirection.values, receipt['direction']),
      );
    }),
    playedCards: nullableFromJson(view['playedCards'], cardsFromJson),
    cardUnderPhoenix: nullableFromJson(view['cardUnderPhoenix'], cardFromJson),
  );
}

// ── Actions ────────────────────────────────────────────────────────────────

Json actionToJson(GameAction action) => {
  'playerId': action.playerId,
  ...switch (action) {
    PlayTurnAction(:final cards, :final inputWish) => {
      'kind': 'playTurn',
      'cards': cardsToJson(cards),
      'inputWish': inputWish.name,
    },
    PassAction() => {'kind': 'pass'},
    GiveDragonAction(:final targetPlayerId) => {
      'kind': 'giveDragon',
      'targetPlayerId': targetPlayerId,
    },
    ConfirmOpponentTurnAction() => {'kind': 'confirmOpponentTurn'},
    CallTichuAction() => {'kind': 'callTichu'},
    GrandTichuDecisionAction(:final call) => {
      'kind': 'grandTichuDecision',
      'call': call,
    },
    SchupfAction(:final toLeft, :final toPartner, :final toRight) => {
      'kind': 'schupf',
      'toLeft': cardToJson(toLeft),
      'toPartner': cardToJson(toPartner),
      'toRight': cardToJson(toRight),
    },
    AcknowledgeSchupfAction() => {'kind': 'acknowledgeSchupf'},
  },
};

GameAction actionFromJson(Object? json) {
  final action = json! as Map;
  final playerId = action['playerId'] as String;
  return switch (action['kind']) {
    'playTurn' => PlayTurnAction(
      playerId: playerId,
      cards: cardsFromJson(action['cards']),
      inputWish: enumByName(
        CardFace.values,
        action['inputWish'] ?? CardFace.none.name,
      ),
    ),
    'pass' => PassAction(playerId: playerId),
    'giveDragon' => GiveDragonAction(
      playerId: playerId,
      targetPlayerId: action['targetPlayerId'] as String,
    ),
    'confirmOpponentTurn' => ConfirmOpponentTurnAction(playerId: playerId),
    'callTichu' => CallTichuAction(playerId: playerId),
    // Sent by earlier versions.
    'callGrandTichu' => GrandTichuDecisionAction(
      playerId: playerId,
      call: true,
    ),
    'grandTichuDecision' => GrandTichuDecisionAction(
      playerId: playerId,
      call: action['call'] as bool? ?? false,
    ),
    'schupf' => SchupfAction(
      playerId: playerId,
      toLeft: cardFromJson(action['toLeft']),
      toPartner: cardFromJson(action['toPartner']),
      toRight: cardFromJson(action['toRight']),
    ),
    'acknowledgeSchupf' => AcknowledgeSchupfAction(playerId: playerId),
    final kind => throw FormatException('Unknown action kind: $kind'),
  };
}
