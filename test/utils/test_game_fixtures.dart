import 'package:tichu/game/card_identifiers.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/game/turn/tichu_data.dart';

const testHumanId = 'player-0';
const testOpponentLeftId = 'player-1';
const testOpponentPartnerId = 'player-2';
const testOpponentRightId = 'player-3';

final testPlayers = [
  const GamePlayer(
    id: testHumanId,
    name: 'You',
    seat: 0,
    type: PlayerType.human,
  ),
  const GamePlayer(
    id: testOpponentLeftId,
    name: 'Opponent 1',
    seat: 1,
    type: PlayerType.automated,
  ),
  const GamePlayer(
    id: testOpponentPartnerId,
    name: 'Opponent 2 (Partner)',
    seat: 2,
    type: PlayerType.automated,
  ),
  const GamePlayer(
    id: testOpponentRightId,
    name: 'Opponent 3',
    seat: 3,
    type: PlayerType.automated,
  ),
];

PlayerSnapshot buildPlayerSnapshot({
  List<GamePlayer>? players,
  List<Card>? hand,
  DeckState? deck,
  String? currentPlayerId,
  String? pendingOpponentPlayerId,
  List<Card>? pendingOpponentCards,
  bool pendingOpponentPass = false,
  bool opponentAwaitingConfirmation = false,
  bool canCallTichu = false,
  bool hasBombInHand = false,
  bool canBomb = false,
  Map<String, int>? opponentCardCounts,
  CardFace activeWish = CardFace.none,
  int trickPoints = 0,
  int consecutivePasses = 0,
  String? lastPlayedBy,
  TichuTurn? lastPlayedTurn,
  String? lastDragonGiveBy,
  String? lastDragonGiveTo,
  String? pendingDragonGiveBy,
  List<String>? pendingDragonGiveTargets,
  ScoreState? scoreState,
  GamePhase phase = GamePhase.play,
  List<String>? schupfCompletedPlayers,
  List<SchupfReceipt>? schupfReceipts,
  List<Card>? playedCards,
}) {
  final myHand =
      hand ??
      [
        Card(CardFace.two, CardColor.red),
        Card(CardFace.three, CardColor.blue),
        Card(CardFace.four, CardColor.green),
      ];
  final counts =
      opponentCardCounts ??
      const {
        testOpponentLeftId: 14,
        testOpponentPartnerId: 14,
        testOpponentRightId: 14,
      };
  return PlayerSnapshot(
    gameId: 'test-game',
    players: players ?? testPlayers,
    hand: myHand,
    opponentCardCounts: counts,
    deck: deck ?? DeckState(TichuTurn(TurnType.empty, const []), CardFace.none),
    trickPoints: trickPoints,
    activeWish: activeWish,
    currentPlayerId: currentPlayerId ?? testOpponentLeftId,
    consecutivePasses: consecutivePasses,
    lastPlayedBy: lastPlayedBy,
    lastPlayedTurn: lastPlayedTurn,
    lastDragonGiveBy: lastDragonGiveBy,
    lastDragonGiveTo: lastDragonGiveTo,
    pendingDragonGiveBy: pendingDragonGiveBy,
    pendingDragonGiveTargets: pendingDragonGiveTargets ?? const [],
    pendingOpponentPlayerId: pendingOpponentPlayerId,
    pendingOpponentCards: pendingOpponentCards ?? const [],
    pendingOpponentPass: pendingOpponentPass,
    scoreState: scoreState ?? ScoreState.initial(),
    opponentAwaitingConfirmation: opponentAwaitingConfirmation,
    phase: phase,
    canCallTichu: canCallTichu,
    hasBombInHand: hasBombInHand,
    canBomb: canBomb,
    grandTichuDecisions: const {},
    schupfCompletedPlayers: schupfCompletedPlayers ?? const [],
    schupfReceipts: schupfReceipts ?? const [],
    playedCards:
        playedCards ??
        (phase == GamePhase.play ? _leftOverCards(myHand, counts) : const []),
  );
}

/// In the play phase every card is in a hand or played: the cards [hand]
/// and [counts] leave over count as played.
List<Card> _leftOverCards(List<Card> hand, Map<String, int> counts) {
  final mine = {for (final c in hand) (c.face, c.color)};
  final held = counts.values.fold<int>(hand.length, (a, b) => a + b);
  return [
    for (final c in cardIdentifiers.values)
      if (!mine.contains((c.face, c.color))) c,
  ].take(56 - held).toList();
}

/// The cards left at the end of [buildRoundEndSnapshot].
final testLastHand = [
  Card(CardFace.phoenix, CardColor.special),
  Card(CardFace.king, CardColor.red),
  Card(CardFace.five, CardColor.blue),
];

/// A finished round in which [last] is left with [cards]
/// (default: [testLastHand]).
PlayerSnapshot buildRoundEndSnapshot({
  required String last,
  RoundEndType endType = RoundEndType.normal,
  bool gameComplete = false,
  List<Card>? cards,
}) {
  final lastHand = cards ?? testLastHand;
  // Around the table, so that no team goes out first and second.
  final lastSeat = testPlayers.indexWhere((player) => player.id == last);
  final order = [
    for (var i = 1; i <= 4; i++) testPlayers[(lastSeat + i) % 4].id,
  ];
  return buildPlayerSnapshot(
    hand: last == testHumanId ? lastHand : const [],
    opponentCardCounts: {
      for (final id in order)
        if (id != testHumanId) id: id == last ? lastHand.length : 0,
    },
    playedCards: [
      for (final card in cardIdentifiers.values)
        if (!lastHand.contains(card)) card,
    ],
    scoreState: ScoreState.initial().copyWith(
      roundComplete: true,
      gameComplete: gameComplete,
      winningTeam: gameComplete ? 0 : null,
      finishOrder: order,
      rounds: [
        RoundScore(
          roundNumber: 1,
          teamOnePoints: 50,
          teamTwoPoints: 50,
          teamOneCardPoints: 50,
          teamTwoCardPoints: 50,
          teamOneBonusPoints: 0,
          teamTwoBonusPoints: 0,
          finishOrder: order,
          roundEndType: endType,
        ),
      ],
    ),
  );
}
