part of 'headless.dart';

/// Compact game records (`--record-games`): one bc-jsonl row per round
/// with the deal (all 14 cards of every seat) and every decision in order,
/// so any feature of any position can be rebuilt later by replaying the
/// round in the deterministic engine. Play rows carry `step` (the index of
/// their action in this list) to find their position again.
///
/// Action codes: `[seat, "g", call]` Grand Tichu decision, `[seat, "t"]`
/// Tichu, `[seat, "G"]` Grand Tichu call, `[seat, "s", left, partner,
/// right]` schupf (card slots), `[seat, "a"]` schupf acknowledged,
/// `[seat, "p", [slots], wish]` play (wish = CardFace index, 0 none; a
/// Phoenix standing for a rank adds that rank: `[seat, "p", [slots],
/// wish, phoenixValue]`),
/// `[seat, "x"]` pass, `[seat, "d", targetSeat]` Dragon gift, `[seat, "c"]`
/// confirm.
///
/// With whole AIs (`--ai`), `ais` names the AI of each seat, so the
/// decisions of an external bot can be told apart from ours.
class _GameRecorder {
  _GameRecorder({this.ais});

  /// The AI spec of each seat (by seat), or null when no `--ai` plays.
  final List<String>? ais;
  List<List<int>>? _deal;
  final List<List<Object>> actions = [];

  int get step => actions.length;

  void startRound(GameEngineState state) {
    actions.clear();
    _deal = [
      for (final p in [...state.players]..sort((a, b) => a.seat - b.seat))
        [
          for (final c in [
            ...state.hands[p.id] ?? const <Card>[],
            ...state.reservedHands[p.id] ?? const <Card>[],
          ])
            cardSlot(c),
        ],
    ];
  }

  void add(GameEngineState state, GameAction action) {
    int seatOf(String id) => state.players.firstWhere((p) => p.id == id).seat;
    final seat = seatOf(action.playerId);
    actions.add(encodeRecordedAction(action, seat, seatOf));
  }

  Map<String, Object?> record(int episode, GameSnapshot end) => {
    'episode': episode,
    'round': end.scoreState.roundNumber,
    'game_record': true,
    'deal': _deal,
    'ais': ?ais,
    'actions': actions,
    'result': [end.scoreState.teamOneRound, end.scoreState.teamTwoRound],
  };
}
