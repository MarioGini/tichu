import 'package:meta/meta.dart';
import 'package:tichu/game/scoring/score_data.dart';
import 'package:tichu/game/turn/tichu_data.dart';

enum TichuCall { none, tichu, grandTichu }

enum RoundEndType { normal, match }

@immutable
class RoundScore {
  final int roundNumber;
  final int teamOnePoints;
  final int teamTwoPoints;
  final int teamOneCardPoints;
  final int teamTwoCardPoints;
  final int teamOneBonusPoints;
  final int teamTwoBonusPoints;

  /// Seats.
  final List<int> finishOrder;
  final RoundEndType roundEndType;

  bool get isMatch => roundEndType == RoundEndType.match;

  const RoundScore({
    required this.roundNumber,
    required this.teamOnePoints,
    required this.teamTwoPoints,
    required this.teamOneCardPoints,
    required this.teamTwoCardPoints,
    required this.teamOneBonusPoints,
    required this.teamTwoBonusPoints,
    required this.finishOrder,
    required this.roundEndType,
  });
}

/// The score of a match and of its current round. Team one sits at the even
/// seats, team two at the odd ones.
@immutable
class ScoreState {
  static const List<int> noPoints = [0, 0, 0, 0];
  static const List<TichuCall> noCalls = [
    TichuCall.none,
    TichuCall.none,
    TichuCall.none,
    TichuCall.none,
  ];

  final int roundNumber;
  final int teamOneTotal;
  final int teamTwoTotal;
  final int teamOneRound;
  final int teamTwoRound;

  /// The points of the tricks each seat won.
  final List<int> playerRoundPoints;
  final bool roundComplete;
  final int targetScore;
  final bool gameComplete;

  /// The seats that are out, the first first.
  final List<int> finishOrder;
  final List<RoundScore> rounds;

  /// By seat.
  final List<TichuCall> tichuCalls;

  const ScoreState({
    this.roundNumber = 1,
    this.teamOneTotal = 0,
    this.teamTwoTotal = 0,
    this.teamOneRound = 0,
    this.teamTwoRound = 0,
    this.playerRoundPoints = noPoints,
    this.roundComplete = false,
    this.targetScore = 1000,
    this.gameComplete = false,
    this.finishOrder = const [],
    this.rounds = const [],
    this.tichuCalls = noCalls,
  });

  /// 0 for team one, 1 for team two, null while the game goes on.
  int? get winningTeam =>
      gameComplete ? (teamOneTotal > teamTwoTotal ? 0 : 1) : null;

  /// The highest call made between [previous] and this state (another
  /// round's calls do not count), or [TichuCall.none].
  TichuCall newCallSince(ScoreState previous) {
    final before = previous.roundNumber == roundNumber
        ? previous.tichuCalls
        : noCalls;
    var highest = TichuCall.none;
    for (var seat = 0; seat < 4; seat++) {
      final call = tichuCalls[seat];
      if (call != before[seat] && call.index > highest.index) highest = call;
    }
    return highest;
  }

  ScoreState copyWith({
    int? roundNumber,
    int? teamOneTotal,
    int? teamTwoTotal,
    int? teamOneRound,
    int? teamTwoRound,
    List<int>? playerRoundPoints,
    bool? roundComplete,
    bool? gameComplete,
    List<int>? finishOrder,
    List<RoundScore>? rounds,
    List<TichuCall>? tichuCalls,
  }) => ScoreState(
    roundNumber: roundNumber ?? this.roundNumber,
    teamOneTotal: teamOneTotal ?? this.teamOneTotal,
    teamTwoTotal: teamTwoTotal ?? this.teamTwoTotal,
    teamOneRound: teamOneRound ?? this.teamOneRound,
    teamTwoRound: teamTwoRound ?? this.teamTwoRound,
    playerRoundPoints: playerRoundPoints ?? this.playerRoundPoints,
    roundComplete: roundComplete ?? this.roundComplete,
    targetScore: targetScore,
    gameComplete: gameComplete ?? this.gameComplete,
    finishOrder: finishOrder ?? this.finishOrder,
    rounds: rounds ?? this.rounds,
    tichuCalls: tichuCalls ?? this.tichuCalls,
  );

  /// The score at the deal of a new round.
  ScoreState newRound() => ScoreState(
    roundNumber: roundComplete ? roundNumber + 1 : roundNumber,
    teamOneTotal: teamOneTotal,
    teamTwoTotal: teamTwoTotal,
    targetScore: targetScore,
    rounds: rounds,
  );

  /// [seat] won a trick worth [points].
  ScoreState withTrick(int seat, int points) => copyWith(
    teamOneRound: teamOneRound + (seat.isEven ? points : 0),
    teamTwoRound: teamTwoRound + (seat.isEven ? 0 : points),
    playerRoundPoints: [...playerRoundPoints]..[seat] += points,
  );

  ScoreState withCall(int seat, TichuCall call) =>
      copyWith(tichuCalls: [...tichuCalls]..[seat] = call);

  /// [seat] played its last card.
  ScoreState withFinished(int seat) =>
      copyWith(finishOrder: [...finishOrder, seat]);

  /// The end of the round, with these cards left in the [hands].
  ///
  /// The last player gives the tricks they won to the player who went out
  /// first, and the cards left in their hand to the opposing team. When the
  /// first two out are partners, their team scores 200 instead.
  ScoreState withRoundEnd(List<List<Card>> hands) {
    final order = [
      ...finishOrder,
      for (var seat = 0; seat < 4; seat++)
        if (!finishOrder.contains(seat)) seat,
    ];
    final first = order.first;
    final last = order.last;
    final isMatch = first.isEven == order[1].isEven;

    // Team one's and team two's points for cards and for calls.
    final cards = [0, 0];
    final bonus = [0, 0];
    if (isMatch) {
      cards[first % 2] = 200;
    } else {
      for (var seat = 0; seat < 4; seat++) {
        cards[(seat == last ? first : seat) % 2] += playerRoundPoints[seat];
      }
      cards[1 - last % 2] += pointsForCards(hands[last]);
    }
    for (var seat = 0; seat < 4; seat++) {
      final stake = tichuCalls[seat].index * 100;
      bonus[seat % 2] += seat == first ? stake : -stake;
    }

    final one = cards[0] + bonus[0];
    final two = cards[1] + bonus[1];
    final totalOne = teamOneTotal + one;
    final totalTwo = teamTwoTotal + two;
    return copyWith(
      teamOneRound: one,
      teamTwoRound: two,
      teamOneTotal: totalOne,
      teamTwoTotal: totalTwo,
      rounds: [
        ...rounds,
        RoundScore(
          roundNumber: roundNumber,
          teamOnePoints: one,
          teamTwoPoints: two,
          teamOneCardPoints: isMatch ? 0 : cards[0],
          teamTwoCardPoints: isMatch ? 0 : cards[1],
          teamOneBonusPoints: bonus[0],
          teamTwoBonusPoints: bonus[1],
          finishOrder: order,
          roundEndType: isMatch ? RoundEndType.match : RoundEndType.normal,
        ),
      ],
      roundComplete: true,
      // The match ends when a team reaches the target; if both do in the
      // same round the higher total wins, and on a tie play goes on until
      // one team is ahead.
      gameComplete:
          (totalOne >= targetScore || totalTwo >= targetScore) &&
          totalOne != totalTwo,
      finishOrder: order,
    );
  }
}
