import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/card_knowledge.dart';
import 'package:tichu/agents/nn/belief_transformer.dart';
import 'package:tichu/agents/nn/move_encoder.dart';
import 'package:tichu/agents/nn/safetensors.dart';
import 'package:tichu/game/round_log.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import 'ai_test_fixtures.dart';

/// `rl/value/belief_fixture.py`: a small random net, and rows from a round's
/// first moves to its last with the outputs PyTorch computes.
const _fixture = 'test/fixtures/belief_transformer_test_net';

void main() {
  final file = Safetensors.parse(
    File('$_fixture.safetensors').readAsBytesSync(),
  );
  final rows = (jsonDecode(File('$_fixture.json').readAsStringSync()) as List)
      .cast<Map<String, dynamic>>();

  for (final simd in [true, false]) {
    test('outputs match PyTorch on every row (simd: $simd)', () {
      final net = BeliefTransformer.read(file, simd: simd);
      expect(rows, hasLength(12));
      for (final (i, row) in rows.indexed) {
        final s = (row['s'] as List).cast<num>().map((x) => x.toDouble());
        final log = MoveSequence([
          for (final move in row['moves'] as List) (move as List).cast<int>(),
        ], (row['playedAt'] as List).cast<int>());
        final out = net.outputs(Float64List.fromList(s.toList()), log);
        final want = (row['outputs'] as List).cast<num>();
        expect(out, hasLength(want.length));
        for (var k = 0; k < want.length; k++) {
          expect(out[k], closeTo(want[k], 1e-3), reason: 'row $i output $k');
        }
      }
    });
  }

  test('encodeMoves gives each move its trick, wish and cards left', () {
    Card c(CardFace face, [CardColor color = CardColor.green]) =>
        Card(face, color);
    RoundLogEntry move(
      int seat,
      List<Card> cards, {
      TurnType trick = TurnType.empty,
      double value = 1,
      int? winner,
      CardFace wish = CardFace.none,
    }) => RoundLogEntry(
      seat: seat,
      turn: getTurn(cards),
      trick: TichuTurn.of(trick, Hand.empty, value),
      trickWinner: winner,
      wish: wish,
    );
    final nines = [c(CardFace.nine), c(CardFace.nine, CardColor.red)];
    final log = encodeMoves(
      aiSnapshot(
        myHand: [c(CardFace.two)],
        otherHands: {
          aiLeft: [c(CardFace.three)],
          aiPartner: [c(CardFace.four)],
          aiRight: [c(CardFace.five)],
        },
        roundLog: [
          move(aiLeft, nines),
          move(
            aiPartner,
            const [],
            trick: TurnType.pair,
            value: 9,
            winner: aiLeft,
            wish: CardFace.king,
          ),
        ],
      ),
      aiSelf,
    );
    expect(log.moves, [
      [1, 0, 0, 0, 4, 0, 12],
      [2, TurnType.pair.index, 9, 2, 1, 13, 14],
    ]);
    expect([
      for (final (slot, at) in log.playedAt.indexed)
        if (at == 0) slot,
    ], unorderedEquals([for (final card in nines) cardSlot(card)]));
  });
}
