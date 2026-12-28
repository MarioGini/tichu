import 'package:tichu/game/engine_state.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import '../utils/test_game_fixtures.dart';

Card fxCard(CardFace face, CardColor color) => Card(face, color);

GameEngineState fxState({
  required GamePhase phase,
  int currentSeat = 0,
  List<List<Card>>? hands,
  DeckState? deck,
}) => GameEngineState(
  gameId: 'g1',
  players: [...testPlayers],
  hands: [
    for (var seat = 0; seat < 4; seat++)
      Hand(hands?[seat] ?? [fxCard(CardFace.ranks[seat], CardColor.red)]),
  ],
  currentSeat: currentSeat,
  phase: phase,
)..deck = deck ?? DeckState.empty();
