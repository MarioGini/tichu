import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/game/card_identifiers.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// The seats of headless games, and of the games they record.
const headlessPlayers = [
  GamePlayer(id: 'auto_1', name: 'P1', seat: 0, type: PlayerType.automated),
  GamePlayer(id: 'auto_2', name: 'P2', seat: 1, type: PlayerType.automated),
  GamePlayer(id: 'auto_3', name: 'P3', seat: 2, type: PlayerType.automated),
  GamePlayer(id: 'auto_4', name: 'P4', seat: 3, type: PlayerType.automated),
];

final Map<int, Card> _bySlot = {
  for (final c in cardIdentifiers.values) cardSlot(c): c,
};

/// The card at [slot] ([cardSlot]).
Card cardOfSlot(int slot) => _bySlot[slot]!;

/// The `actions` entry of [action] by the player in [seat] ([seatOf]
/// gives the seat of a target player): see `_GameRecorder` for the codes.
/// A play holding a Phoenix that stands for a rank (in a straight, a full
/// house, ...) records that rank as a fifth element, since the slot alone
/// leaves it open: `[seat, "p", [slots], wish, phoenixValue]`.
List<Object> encodeRecordedAction(
  GameAction action,
  int seat,
  int Function(String playerId) seatOf,
) => switch (action) {
  GrandTichuDecisionAction(:final call) => [seat, 'g', if (call) 1 else 0],
  CallTichuAction() => [seat, 't'],
  CallGrandTichuAction() => [seat, 'G'],
  SchupfAction(:final toLeft, :final toPartner, :final toRight) => [
    seat,
    's',
    cardSlot(toLeft),
    cardSlot(toPartner),
    cardSlot(toRight),
  ],
  AcknowledgeSchupfAction() => [seat, 'a'],
  PlayTurnAction(:final cards, :final inputWish) => [
    seat,
    'p',
    // In the engine's order, whoever made the play.
    [
      for (final c in [...cards]..sort(compareCards)) cardSlot(c),
    ],
    inputWish.index,
    for (final c in cards)
      if (c.face == CardFace.phoenix &&
          c.value != Card.getValue(CardFace.phoenix))
        c.value,
  ],
  PassAction() => [seat, 'x'],
  GiveDragonAction(:final targetPlayerId) => [
    seat,
    'd',
    seatOf(targetPlayerId),
  ],
  ConfirmOpponentTurnAction() => [seat, 'c'],
  _ => [seat, action.runtimeType.toString()],
};

/// The action of a recorded round's `actions` entry
/// ([encodeRecordedAction]).
GameAction decodeRecordedAction(List<dynamic> a) {
  final id = headlessPlayers[a[0] as int].id;
  return switch (a[1] as String) {
    'g' => GrandTichuDecisionAction(playerId: id, call: a[2] == 1),
    't' => CallTichuAction(playerId: id),
    'G' => CallGrandTichuAction(playerId: id),
    's' => SchupfAction(
      playerId: id,
      toLeft: cardOfSlot(a[2] as int),
      toPartner: cardOfSlot(a[3] as int),
      toRight: cardOfSlot(a[4] as int),
    ),
    'a' => AcknowledgeSchupfAction(playerId: id),
    'p' => PlayTurnAction(
      playerId: id,
      cards: [
        for (final s in a[2] as List<dynamic>)
          if (a.length > 4 && cardOfSlot(s as int).face == CardFace.phoenix)
            Card.phoenix((a[4] as num).toDouble())
          else
            cardOfSlot(s as int),
      ],
      inputWish: CardFace.values[a[3] as int],
    ),
    'x' => PassAction(playerId: id),
    'd' => GiveDragonAction(
      playerId: id,
      targetPlayerId: headlessPlayers[a[2] as int].id,
    ),
    'c' => ConfirmOpponentTurnAction(playerId: id),
    final other => throw StateError('unknown action code $other'),
  };
}

/// Deals the recorded round [record] in [state] ([round] > 0 starts a new
/// round first): the first 8 cards in hand, the other 6 reserved.
void dealRecordedRound(
  GameEngine engine,
  GameEngineState state,
  Map<String, dynamic> record,
  int round,
) {
  if (round > 0) engine.startNewRound(state);
  final deal = record['deal'] as List<dynamic>;
  for (var seat = 0; seat < 4; seat++) {
    final cards = [
      for (final s in deal[seat] as List<dynamic>) cardOfSlot(s as int),
    ];
    state.hands[headlessPlayers[seat].id] = cards.sublist(0, 8);
    state.reservedHands[headlessPlayers[seat].id] = cards.sublist(8);
  }
}

/// Order-independent identity of a card set (the Phoenix by its slot, so
/// its assigned value does not matter).
String _cardKey(List<Card> cards) =>
    ([for (final c in cards) cardSlot(c)]..sort()).join(',');

/// What the play net tells apart: the move generator offers one
/// representative per combination (type, rank, the ranks of its cards
/// other than the Phoenix, Phoenix or not), whatever its suits. The ranks
/// tell full houses with the same triplet apart.
String _classKey(TichuTurn turn) =>
    '${turn.type.name}|${turn.value}|'
    '${turn.cards.any((c) => c.face == CardFace.phoenix)}|'
    '${([for (final c in turn.cards)
      if (c.face != CardFace.phoenix) c.face.index]..sort()).join(',')}';

/// The index in [turns] of the legal turn that plays [cards]: the same
/// cards, else their class; -1 when the play net has no such action.
int turnIndexOf(List<TichuTurn> turns, List<Card> cards) {
  final exact = _cardKey(cards);
  final i = turns.indexWhere((t) => _cardKey(t.cards) == exact);
  if (i >= 0) return i;
  final cls = _classKey(getTurn(cards));
  return turns.indexWhere((t) => _classKey(t) == cls);
}
