import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/tichu_data.dart';

sealed class GameAction {
  final String playerId;

  const GameAction({required this.playerId});
}

class PlayTurnAction extends GameAction {
  /// The play of [cards], as a person or a client picked them ([getTurn]).
  PlayTurnAction({
    required super.playerId,
    required List<Card> cards,
    this.inputWish = CardFace.none,
  }) : turn = getTurn(cards);

  const PlayTurnAction.of(
    this.turn, {
    required super.playerId,
    this.inputWish = CardFace.none,
  });

  final TichuTurn turn;
  final CardFace inputWish;

  List<Card> get cards => turn.cards;
}

class PassAction extends GameAction {
  const PassAction({required super.playerId});
}

class GiveDragonAction extends GameAction {
  final String targetPlayerId;

  const GiveDragonAction({
    required super.playerId,
    required this.targetPlayerId,
  });
}

class ConfirmOpponentTurnAction extends GameAction {
  const ConfirmOpponentTurnAction({required super.playerId});
}

class CallTichuAction extends GameAction {
  const CallTichuAction({required super.playerId});
}

class GrandTichuDecisionAction extends GameAction {
  final bool call;

  const GrandTichuDecisionAction({required super.playerId, required this.call});
}

class SchupfAction extends GameAction {
  final Card toLeft;
  final Card toPartner;
  final Card toRight;

  /// For the seats 1, 2 and 3 after the giver's.
  List<Card> get cards => [toLeft, toPartner, toRight];

  const SchupfAction({
    required super.playerId,
    required this.toLeft,
    required this.toPartner,
    required this.toRight,
  });
}

class AcknowledgeSchupfAction extends GameAction {
  const AcknowledgeSchupfAction({required super.playerId});
}
