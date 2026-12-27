import 'package:tichu/game/engine_state.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/round_log.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/services/transport/game_json.dart';

/// A whole [GameEngineState] as JSON, for a web worker (the web's endgame
/// search, `search_workers_web.dart`): dart2js workers share no Dart
/// objects.
Json engineStateToJson(GameEngineState state) => {
  'gameId': state.gameId,
  'players': [for (final player in state.players) playerToJson(player)],
  'hands': handsToJson(state.hands),
  'reserved': handsToJson(state.reserved),
  'score': scoreToJson(state.score, state.players),
  'phase': state.phase.name,
  'currentSeat': state.currentSeat,
  'deck': {'turn': turnToJson(state.deck.turn), 'wish': state.deck.wish.name},
  'lastPlayedBy': state.lastPlayedBy,
  'lastPlayedTurn': nullableToJson(state.lastPlayedTurn, turnToJson),
  'trickCards': cardsToJson(state.trickCards),
  'consecutivePasses': state.consecutivePasses,
  'pendingDragonGiveBy': state.pendingDragonGiveBy,
  'lastDragonGiveBy': state.lastDragonGiveBy,
  'lastDragonGiveTo': state.lastDragonGiveTo,
  'hasPlayed': state.hasPlayed,
  'grandTichuDecisions': state.grandTichuDecisions,
  'schupf': [
    for (final action in state.schupf) nullableToJson(action, actionToJson),
  ],
  'schupfUnread': state.schupfUnread,
  'roundLog': [
    for (final entry in state.roundLog)
      {
        'seat': entry.seat,
        'cards': cardsToJson(entry.cards),
        'trickType': entry.trickType.name,
        'trickValue': entry.trickValue,
        'trickWinner': entry.trickWinner,
        'wish': entry.wish.name,
      },
  ],
};

/// The state [engineStateToJson] wrote.
GameEngineState engineStateFromJson(Json json) {
  final players = listFromJson(json['players'], playerFromJson);
  final state =
      GameEngineState(
          gameId: json['gameId'] as String,
          players: players,
          hands: handsFromJson(json['hands']),
          reserved: handsFromJson(json['reserved']),
          score: scoreFromJson(json['score'], players),
          currentSeat: json['currentSeat'] as int,
          phase: enumByName(GamePhase.values, json['phase']),
        )
        ..deck = deckFromJson(json['deck'])
        ..lastPlayedBy = json['lastPlayedBy'] as int?
        ..lastPlayedTurn = nullableFromJson(
          json['lastPlayedTurn'],
          turnFromJson,
        )
        ..consecutivePasses = json['consecutivePasses'] as int
        ..pendingDragonGiveBy = json['pendingDragonGiveBy'] as int?
        ..lastDragonGiveBy = json['lastDragonGiveBy'] as int?
        ..lastDragonGiveTo = json['lastDragonGiveTo'] as int?;
  state.trickCards.addAll(cardsFromJson(json['trickCards']));
  state.hasPlayed.setAll(0, (json['hasPlayed'] as List).cast());
  state.grandTichuDecisions.setAll(
    0,
    (json['grandTichuDecisions'] as List).cast(),
  );
  state.schupf.setAll(0, [
    for (final action in json['schupf'] as List)
      nullableFromJson(action, actionFromJson) as SchupfAction?,
  ]);
  state.schupfUnread.setAll(0, (json['schupfUnread'] as List).cast());
  state.roundLog.addAll(
    listFromJson(json['roundLog'], (item) {
      final entry = item! as Map;
      return RoundLogEntry(
        seat: entry['seat'] as int,
        cards: cardsFromJson(entry['cards']),
        trickType: enumByName(TurnType.values, entry['trickType']),
        trickValue: (entry['trickValue'] as num).toDouble(),
        trickWinner: entry['trickWinner'] as int?,
        wish: enumByName(CardFace.values, entry['wish']),
      );
    }),
  );
  return state;
}

/// Hands by seat.
List<List<Json>> handsToJson(List<Hand> hands) => [
  for (final hand in hands) cardsToJson(hand.cards),
];

List<Hand> handsFromJson(Object? json) =>
    listFromJson(json, (cards) => Hand(cardsFromJson(cards)));
