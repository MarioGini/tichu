import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_exceptions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/full_deck.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// A `game_record` row (`_GameRecorder` describes it).
typedef GameRecordRow = Map<String, dynamic>;

/// The seats of headless games, and of the games they record.
const headlessPlayers = [
  GamePlayer(id: 'auto_1', name: 'P1', seat: 0, type: PlayerType.automated),
  GamePlayer(id: 'auto_2', name: 'P2', seat: 1, type: PlayerType.automated),
  GamePlayer(id: 'auto_3', name: 'P3', seat: 2, type: PlayerType.automated),
  GamePlayer(id: 'auto_4', name: 'P4', seat: 3, type: PlayerType.automated),
];

final List<Card> _bySlot = [...fullDeck]
  ..sort((a, b) => cardSlot(a) - cardSlot(b));

/// The card at [slot] ([cardSlot]).
Card cardOfSlot(int slot) => _bySlot[slot];

/// The `actions` entry of [action] in a round of [state]'s game: see
/// `_GameRecorder` for the codes.
/// A play holding a Phoenix that stands for a rank (in a straight, a full
/// house, ...) records that rank as a fifth element, since the slot alone
/// leaves it open: `[seat, "p", [slots], wish, phoenixValue]`.
List<Object> encodeRecordedAction(GameEngineState state, GameAction action) {
  final seat = state.seatOf(action.playerId);
  return switch (action) {
    GrandTichuDecisionAction(:final call) => [seat, 'g', if (call) 1 else 0],
    CallTichuAction() => [seat, 't'],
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
      [for (final c in inOrder(cards)) cardSlot(c)],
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
      state.seatOf(targetPlayerId),
    ],
    ConfirmOpponentTurnAction() => [seat, 'c'],
  };
}

/// The action of a recorded round's `actions` entry
/// ([encodeRecordedAction]).
GameAction decodeRecordedAction(List<dynamic> a) {
  final id = headlessPlayers[a[0] as int].id;
  return switch (a[1] as String) {
    'g' => GrandTichuDecisionAction(playerId: id, call: a[2] == 1),
    't' => CallTichuAction(playerId: id),
    // Written by earlier versions.
    'G' => GrandTichuDecisionAction(playerId: id, call: true),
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
  GameRecordRow record,
  int round,
) {
  if (round > 0) engine.startNewRound(state);
  final deal = record['deal'] as List<dynamic>;
  for (var seat = 0; seat < 4; seat++) {
    final cards = [
      for (final s in deal[seat] as List<dynamic>) cardOfSlot(s as int),
    ];
    state.hands[seat] = Hand(cards.take(8));
    state.reserved[seat] = Hand(cards.skip(8));
  }
}

/// Turns recorded games into packed rows for a trainer: reads game records
/// from stdin, replays every round in the engine and asks [collect] before
/// every action for the rows it is worth (added to `rows`, the round's so
/// far). A round that ends with its recorded result is handed to [write],
/// whose bytes go to stdout; the others are skipped, and so is the rest of
/// a match after a recorded move the current rules reject (records from
/// before a rule fix). Returns the counts for a message on stderr.
Future<({int rounds, int skipped, int rows})> convertRecords<T>({
  required FutureOr<void> Function(
    List<T> rows,
    GameRecordRow record,
    GameEngineState state,
    GameAction action,
  )
  collect,
  required void Function(
    BytesBuilder out,
    List<T> rows,
    GameRecordRow record,
    int round,
    GameEngineState end,
  )
  write,
}) async {
  final matches = <int, List<GameRecordRow>>{};
  await for (final line
      in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    if (!line.contains('"game_record"')) continue;
    final row = jsonDecode(line) as GameRecordRow;
    (matches[row['episode'] as int] ??= []).add(row);
  }
  final out = BytesBuilder(copy: false);
  var rounds = 0;
  var skipped = 0;
  var written = 0;
  for (final MapEntry(key: match, value: records) in matches.entries) {
    records.sort((a, b) => (a['round'] as int).compareTo(b['round'] as int));
    final engine = GameEngine(random: Random(0));
    final state = engine.createGame(
      gameId: 'match_$match',
      players: headlessPlayers,
    );
    for (final (round, record) in records.indexed) {
      dealRecordedRound(engine, state, record, round);
      final rows = <T>[];
      rounds++;
      try {
        for (final entry in record['actions'] as List<dynamic>) {
          final action = decodeRecordedAction(entry as List<dynamic>);
          await collect(rows, record, state, action);
          engine.applyAction(state, action);
        }
      } on IllegalActionException {
        skipped++;
        break;
      }
      if (!endedAsRecorded(state, record)) {
        skipped++;
        continue;
      }
      write(out, rows, record, round, state);
      written += rows.length;
      if (out.length >= 1 << 20) stdout.add(out.takeBytes());
    }
  }
  stdout.add(out.takeBytes());
  await stdout.flush();
  return (rounds: rounds, skipped: skipped, rows: written);
}

/// Whether the round of [state] ended with the result in [record].
bool endedAsRecorded(GameEngineState state, GameRecordRow record) {
  final score = state.score;
  final result = record['result'] as List<dynamic>;
  return score.roundComplete &&
      score.teamOneRound == result[0] &&
      score.teamTwoRound == result[1];
}

/// Who holds each card slot, seen from [seat]: 0 the left opponent, 1 the
/// partner, 2 the right one, -1 the player or nobody.
List<int> holdersAround(List<Hand> hands, int seat) {
  final holders = List<int>.filled(CardKnowledge.slotCount, -1);
  for (var k = 0; k < 3; k++) {
    for (final card in hands[(seat + 1 + k) % 4]) {
      holders[cardSlot(card)] = k;
    }
  }
  return holders;
}

/// How a round ended for a player: `first` out and `last` (0 self, 1 left,
/// 2 partner, 3 right; `last` -1 after a double victory), `doubleWin` 0 us,
/// 1 them, 2 none, both teams' points and our minus their points without
/// the call bonuses.
typedef RoundOutcome = ({
  int first,
  int last,
  int doubleWin,
  int us,
  int them,
  int cardLead,
});

/// The outcome of the last round of [score] for the player at [seat].
RoundOutcome outcomeFor(ScoreState score, int seat) {
  final order = score.finishOrder;
  final round = score.rounds.last;
  final cardLead =
      (score.teamOneRound - round.teamOneBonusPoints) -
      (score.teamTwoRound - round.teamTwoBonusPoints);
  final even = seat.isEven;
  return (
    first: (order.first - seat) % 4,
    last: round.isMatch ? -1 : (order.last - seat) % 4,
    doubleWin: !round.isMatch
        ? 2
        : order.first.isEven == even
        ? 0
        : 1,
    us: even ? score.teamOneRound : score.teamTwoRound,
    them: even ? score.teamTwoRound : score.teamOneRound,
    cardLead: even ? cardLead : -cardLead,
  );
}
