import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/simulation.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/headless/play_options.dart';
import 'package:tichu/headless/recorded_games.dart';

void main() {
  final state = simulationEngine.createGame(
    gameId: 'recorded',
    players: headlessPlayers,
  );

  PlayTurnAction replayed(PlayTurnAction action) =>
      decodeRecordedAction(encodeRecordedAction(state, action))
          as PlayTurnAction;

  test('a Phoenix straight replays with the rank the Phoenix stood for', () {
    // 5-6-7-8 + Phoenix as a 4 is the straight 4-8, which a 5-9 beats; the
    // Phoenix's slot alone would replay as the higher reading 5-9.
    final straight = PlayTurnAction(
      playerId: headlessPlayers[2].id,
      cards: [
        Card(CardFace.eight, CardColor.blue),
        Card(CardFace.seven, CardColor.red),
        Card(CardFace.six, CardColor.black),
        Card(CardFace.five, CardColor.blue),
        const Card.phoenix(4),
      ],
    );
    final encoded = encodeRecordedAction(state, straight);
    expect(encoded.last, 4.0);

    final cards = replayed(straight).cards;
    expect(cards.last.face, CardFace.phoenix);
    expect(cards.last.value, 4.0);
    expect(getTurn(cards).value, getTurn(straight.cards).value);
  });

  test('a play without a ranked Phoenix keeps its four elements', () {
    final single = PlayTurnAction(
      playerId: headlessPlayers[1].id,
      cards: [Card(CardFace.phoenix, CardColor.special)],
    );
    expect(encodeRecordedAction(state, single), hasLength(4));
    expect(replayed(single).cards.single.face, CardFace.phoenix);
  });

  test('turnIndexOf finds the same cards, else the same class of play', () {
    final red = Card(CardFace.nine, CardColor.red);
    final blue = Card(CardFace.nine, CardColor.blue);
    final turns = [
      getTurn([Card(CardFace.three, CardColor.red)]),
      getTurn([red]),
      getTurn([Card(CardFace.king, CardColor.green)]),
    ];
    expect(turnIndexOf(turns, getTurn([red])), 1);
    // The move generator offers one nine; the other suit is the same action.
    expect(turnIndexOf(turns, getTurn([blue])), 1);
    expect(
      turnIndexOf(turns, getTurn([Card(CardFace.ace, CardColor.red)])),
      -1,
    );
  });

  test('turnIndexOf tells full houses with the same triplet apart', () {
    Card c(CardFace face, CardColor color) => Card(face, color);
    final fives = [
      c(CardFace.five, CardColor.red),
      c(CardFace.five, CardColor.blue),
      c(CardFace.five, CardColor.green),
    ];
    final turns = [
      getTurn([
        ...fives,
        c(CardFace.three, CardColor.red),
        c(CardFace.three, CardColor.blue),
      ]),
      getTurn([
        ...fives,
        c(CardFace.seven, CardColor.red),
        c(CardFace.seven, CardColor.blue),
      ]),
    ];
    final played = [
      c(CardFace.five, CardColor.black),
      ...fives.skip(1),
      c(CardFace.seven, CardColor.red),
      c(CardFace.seven, CardColor.blue),
    ];
    expect(turnIndexOf(turns, getTurn(played)), 1);
  });

  test('turnIndexOf tells the two straights of the same cards apart', () {
    TichuTurn straight(double phoenix) => getTurn([
      Card(CardFace.eight, CardColor.blue),
      Card(CardFace.seven, CardColor.red),
      Card(CardFace.six, CardColor.black),
      Card(CardFace.five, CardColor.blue),
      Card.phoenix(phoenix),
    ]);
    final turns = [straight(9), straight(4)];
    expect(turnIndexOf(turns, straight(9)), 0);
    expect(turnIndexOf(turns, straight(4)), 1);
  });
}
