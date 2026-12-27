import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:tichu/agents/tichu_ai.dart';
import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/turn/move_generator.dart';
import 'package:tichu/game/turn/rules.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// A bot from another project (`tool/external/README.md`), played through
/// a bridge process that keeps a copy of the game in that project's own
/// engine. Our engine stays the referee: the bridge is told every deal
/// ([roundStarted]) and every applied action ([applied]), and the bot's
/// seats ask it for their decisions.
///
/// The bridge's copy of the game holds every hand (it is the referee's
/// copy), but the bot there decides from its own seat's view only, as in
/// its own arena.
///
/// Protocol: one JSON object per line each way, every request answered by
/// one line; an answer with `error` is an [ExternalBotException]. Cards
/// are numbered 0..55: a normal card is `suit * 13 + rank - 2` (suits
/// black, green, red, blue; ranks 2..14), then Mah Jong 52, Dog 53,
/// Phoenix 54, Dragon 55. Seats are ours (play passes to seat + 1, and
/// "left" is seat + 1).
class ExternalAi implements TichuAi, TableObserver {
  @override
  final String name;
  final String executable;
  final List<String> arguments;
  final String workingDirectory;

  ExternalAi(
    this.name, {
    required this.executable,
    required this.arguments,
    required this.workingDirectory,
  });

  /// The bridge, started on the first request.
  Future<_Bridge>? _started;
  Future<_Bridge> get _bridge =>
      _started ??= _Bridge.start(executable, arguments, workingDirectory);

  /// The turn (round, actions so far) whose Tichu question was asked.
  final _tichuAsked = <String>{};

  @override
  AiPlayer player(int seat) => _ExternalPlayer(seat, this);

  Future<Map<String, Object?>> _call(Map<String, Object?> request) async =>
      (await _bridge).call(request);

  @override
  Future<void> roundStarted(GameEngineState state) async {
    _tichuAsked.clear();
    final score = state.score;
    await _call({
      'op': 'round',
      'game': state.gameId,
      'hands': [
        for (var seat = 0; seat < 4; seat++)
          [
            for (final card in [...state.hands[seat], ...state.reserved[seat]])
              cardIndex(card),
          ],
      ],
      'scores': [score.teamOneTotal, score.teamTwoTotal],
    });
  }

  @override
  Future<void> applied(GameEngineState state, GameAction action) async {
    final s = state.seatOf(action.playerId);
    final event = switch (action) {
      GrandTichuDecisionAction(:final call) => {
        'op': 'grand',
        'seat': s,
        'call': call,
      },
      CallTichuAction() => {'op': 'tichu', 'seat': s},
      SchupfAction(:final toLeft, :final toPartner, :final toRight) => {
        'op': 'schupf',
        'seat': s,
        'left': cardIndex(toLeft),
        'partner': cardIndex(toPartner),
        'right': cardIndex(toRight),
      },
      PlayTurnAction(:final cards, :final inputWish) => {
        'op': 'play',
        'seat': s,
        'cards': [for (final card in cards) cardIndex(card)],
        'wish': inputWish == CardFace.none
            ? null
            : Card.getValue(inputWish).toInt(),
      },
      PassAction() => {'op': 'pass', 'seat': s},
      GiveDragonAction(:final targetPlayerId) => {
        'op': 'dragon',
        'seat': s,
        'to': state.seatOf(targetPlayerId),
      },
      AcknowledgeSchupfAction() || ConfirmOpponentTurnAction() => null,
    };
    if (event != null) await _call(event);
  }

  @override
  Future<void> close() async => (await _started)?.close();
}

/// The bridge's answer could not be played: a move our rules forbid, or the
/// bridge's engine refused one of ours (the two rule sets differ there).
/// Like an `IllegalActionException`, it comes from outside: the driver
/// abandons the game and reports it.
class ExternalBotException implements Exception {
  const ExternalBotException(this.message);

  final String message;

  @override
  String toString() => 'External bot: $message';
}

/// The card's number on the wire (see [ExternalAi]).
int cardIndex(Card card) => switch (card.face) {
  CardFace.mahJong => 52,
  CardFace.dog => 53,
  CardFace.phoenix => 54,
  CardFace.dragon => 55,
  CardFace.none => throw StateError('No card has face none.'),
  _ => card.color.index * 13 + card.value.toInt() - 2,
};

class _ExternalPlayer implements AiPlayer {
  @override
  final int seat;
  final ExternalAi ai;

  _ExternalPlayer(this.seat, this.ai);

  @override
  Future<GameAction?> decide(
    DecisionRequest request,
    GameSnapshot snapshot,
    GameEngineState state,
  ) async {
    final playerId = snapshot.players[seat].id;
    Future<Map<String, Object?>> ask(
      String kind, [
      Map<String, Object?> view = const {},
    ]) => ai._call({'op': 'decide', 'kind': kind, 'seat': seat, ...view});
    final hand = snapshot.hands[seat];

    switch (request.decision) {
      case Decision.schupfReceipt:
        return AcknowledgeSchupfAction(playerId: playerId);
      case Decision.preSchupfTichu:
        // No bridge's bot calls Tichu before the exchange.
        return null;
      case Decision.grandTichu:
        final answer = await ask('grand');
        return GrandTichuDecisionAction(
          playerId: playerId,
          call: _flag(answer, 'call'),
        );
      case Decision.schupf:
        final answer = await ask('schupf');
        final picks = [
          for (final key in const ['left', 'partner', 'right'])
            _cardFrom(hand, _number(answer, key)),
        ];
        if (picks.toSet().length != 3) {
          throw ExternalBotException('passed one card twice: $answer');
        }
        return SchupfAction(
          playerId: playerId,
          toLeft: picks[0],
          toPartner: picks[1],
          toRight: picks[2],
        );
      case Decision.dragonGive:
        final answer = await ask('dragon');
        final to = _number(answer, 'to');
        if (to != (seat + 1) % 4 && to != (seat + 3) % 4) {
          throw ExternalBotException('gave the Dragon to seat $to');
        }
        return GiveDragonAction(
          playerId: playerId,
          targetPlayerId: snapshot.players[to].id,
        );
      case Decision.turn:
        final turnKey =
            '${snapshot.scoreState.roundNumber}:'
            '${state.roundLog.length}:$seat';
        if (snapshot.canCallTichu(seat) &&
            ai._tichuAsked.add(turnKey) &&
            _flag(await ask('tichu'), 'call')) {
          return CallTichuAction(playerId: playerId);
        }
        // Our trick and wish, for the bridge to check its mirror against.
        final deck = snapshot.deck;
        return _play(
          await ask('play', {
            'trick': [for (final c in deck.turn.cards) cardIndex(c)],
            'wish': deck.wish == CardFace.none
                ? null
                : Card.getValue(deck.wish).toInt(),
          }),
          playerId,
          deck,
          hand,
        );
    }
  }

  /// Our action for the bridge's play [answer]: its cards as a legal
  /// turn here, or a pass.
  GameAction _play(
    Map<String, Object?> answer,
    String playerId,
    DeckState deck,
    List<Card> hand,
  ) {
    if (answer['pass'] == true) {
      if (!mayPass(deck, hand)) {
        throw const ExternalBotException('passed where it must play');
      }
      return PassAction(playerId: playerId);
    }
    final cards = answer['cards'];
    if (cards is! List || cards.any((i) => i is! int)) {
      throw ExternalBotException('no cards in $answer');
    }
    final wanted = [for (final i in cards) i as int]..sort();
    final turn = _legalTurn(wanted, deck, hand);
    return PlayTurnAction(
      playerId: playerId,
      cards: turn.cards,
      inputWish: _wish(answer['wish'], turn),
    );
  }

  /// The wish of a play: none, or a rank 2..14 named with the Mah Jong.
  CardFace _wish(Object? wish, TichuTurn turn) {
    if (wish == null) return CardFace.none;
    if (!holdsFace(turn.cards, CardFace.mahJong)) {
      throw ExternalBotException('wished $wish without the Mah Jong');
    }
    final face = wish is int
        ? CardFace.values.where((f) => f.isRank && Card.getValue(f) == wish)
        : const <CardFace>[];
    if (face.isEmpty) throw ExternalBotException('wished $wish');
    return face.first;
  }

  bool _flag(Map<String, Object?> answer, String key) => switch (answer[key]) {
    final bool flag => flag,
    _ => throw ExternalBotException('no $key in $answer'),
  };

  int _number(Map<String, Object?> answer, String key) => switch (answer[key]) {
    final int n => n,
    _ => throw ExternalBotException('no $key in $answer'),
  };

  /// [wanted] as a legal turn: the move generator's (which gives the
  /// Phoenix its value on the trick), else the same cards in other suits
  /// (the generator lists one choice of suits per shape).
  TichuTurn _legalTurn(List<int> wanted, DeckState deck, List<Card> hand) {
    for (final turn in generateLegalTurns(deck, hand)) {
      final cards = [for (final c in turn.cards) cardIndex(c)]..sort();
      if (cards.length == wanted.length &&
          Iterable<int>.generate(cards.length)
              .every((i) => cards[i] == wanted[i])) {
        return turn;
      }
    }
    final cards = [for (final i in wanted) _cardFrom(hand, i)];
    final turn = legalTurn(deck, cards, hand);
    if (turn == null) {
      throw ExternalBotException(
        'played $wanted, not legal here (trick ${deck.turn.type.name} '
        '${[for (final c in deck.turn.cards) cardIndex(c)]}, wish '
        '${deck.wish.name}, hand ${[for (final c in hand) cardIndex(c)]})',
      );
    }
    return turn;
  }

  Card _cardFrom(List<Card> hand, int index) => hand.firstWhere(
    (c) => cardIndex(c) == index,
    orElse: () => throw ExternalBotException('card $index not held'),
  );
}

/// The bridge process: requests in on stdin, answers out on stdout, its
/// stderr passed through to ours.
class _Bridge {
  final Process process;
  final StreamIterator<String> lines;

  _Bridge(this.process)
    : lines = StreamIterator(
        process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      ) {
    // Line by line, so our own warnings can still go to stderr.
    process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(stderr.writeln);
  }

  static Future<_Bridge> start(
    String executable,
    List<String> arguments,
    String workingDirectory,
  ) async => _Bridge(
    await Process.start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
    ),
  );

  Future<Map<String, Object?>> call(Map<String, Object?> request) async {
    process.stdin.writeln(jsonEncode(request));
    if (!await lines.moveNext()) {
      throw StateError(
        'The bridge exited (code ${await process.exitCode}) on $request.',
      );
    }
    final answer = jsonDecode(lines.current) as Map<String, Object?>;
    if (answer['error'] case final String error) {
      throw ExternalBotException(
        '${request['op']} ${request['kind'] ?? ''} '
        'seat ${request['seat'] ?? '-'}: $error',
      );
    }
    return answer;
  }

  Future<void> close() async {
    await process.stdin.close();
    // The exit code waits for stdout to be drained.
    await lines.cancel();
    await process.exitCode;
  }
}
