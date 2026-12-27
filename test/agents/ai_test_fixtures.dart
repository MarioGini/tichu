import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/round_log.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// Seats.
const aiSelf = 0;
const aiLeft = 1;
const aiPartner = 2;
const aiRight = 3;

final List<GamePlayer> aiTestPlayers = [
  for (var seat = 0; seat < 4; seat++)
    GamePlayer(
      id: 'ai-$seat',
      name: 'AI-$seat',
      seat: seat,
      type: PlayerType.automated,
    ),
];

List<Card> aiDefaultHand() => [
  Card(CardFace.two, CardColor.red),
  Card(CardFace.five, CardColor.blue),
  Card(CardFace.eight, CardColor.green),
  Card(CardFace.jack, CardColor.black),
  Card(CardFace.king, CardColor.red),
];

/// A turn of the player at [aiSelf] unless [currentSeat] says otherwise;
/// maps are by seat, for the seats that matter.
GameSnapshot aiSnapshot({
  required List<Card> myHand,
  DeckState? deck,
  Map<int, List<Card>> otherHands = const {},
  Map<int, TichuCall> tichuCalls = const {},
  Set<int> hasPlayed = const {},
  int currentSeat = aiSelf,
  int? lastPlayedBy,
  TichuTurn? lastPlayedTurn,
  int trickPoints = 0,
  int roundNumber = 1,
  List<int> finishOrder = const [],
  List<GamePlayer>? players,
  Map<int, SchupfAction> schupf = const {},
  List<RoundLogEntry> roundLog = const [],
}) => GameSnapshot(
  gameId: 'ai-test-game',
  players: players ?? aiTestPlayers,
  hands: [
    Hand(myHand),
    for (var seat = 1; seat < 4; seat++)
      Hand(otherHands[seat] ?? aiDefaultHand()),
  ],
  deck: deck ?? DeckState.empty(),
  trickPoints: trickPoints,
  currentSeat: currentSeat,
  lastPlayedBy: lastPlayedBy,
  lastPlayedTurn: lastPlayedTurn,
  scoreState: ScoreState(
    roundNumber: roundNumber,
    finishOrder: finishOrder,
    tichuCalls: [
      for (var seat = 0; seat < 4; seat++) tichuCalls[seat] ?? TichuCall.none,
    ],
  ),
  phase: GamePhase.play,
  hasPlayed: [for (var seat = 0; seat < 4; seat++) hasPlayed.contains(seat)],
  schupf: [for (var seat = 0; seat < 4; seat++) schupf[seat]],
  roundLog: roundLog,
);
