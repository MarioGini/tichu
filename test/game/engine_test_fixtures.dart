import 'package:tichu/game/engine_state.dart';
import 'package:tichu/game/game_types.dart';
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
  hands:
      hands ??
      [
        [fxCard(CardFace.two, CardColor.red)],
        [fxCard(CardFace.three, CardColor.red)],
        [fxCard(CardFace.four, CardColor.red)],
        [fxCard(CardFace.five, CardColor.red)],
      ],
  currentSeat: currentSeat,
  phase: phase,
)..deck = deck ?? DeckState.empty();
