import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/headless/ai_specs.dart';
import 'package:tichu/headless/hybrid_ai.dart';

import '../agents/ai_test_fixtures.dart';

void main() {
  HybridPart part(Map<String, TichuCall> calls) =>
      HybridPart.ofPlay(_snapshot(calls), aiTestSelfId);

  test('a play belongs to the call on the table, our own first', () {
    expect(part({}), HybridPart.quiet);
    expect(part({aiTestLeftId: TichuCall.none}), HybridPart.quiet);
    expect(part({aiTestSelfId: TichuCall.tichu}), HybridPart.ours);
    expect(part({aiTestPartnerId: TichuCall.grandTichu}), HybridPart.ours);
    expect(part({aiTestRightId: TichuCall.tichu}), HybridPart.theirs);
    expect(
      part({aiTestLeftId: TichuCall.tichu, aiTestPartnerId: TichuCall.tichu}),
      HybridPart.ours,
    );
  });

  test('tichubot= names the parts TichuBot decides', () {
    expect(hybridParts('x', 'schupf+ours'), {
      HybridPart.schupf,
      HybridPart.ours,
    });
    expect(() => hybridParts('x', 'schupf+wish'), throwsFormatException);
    expect(() => loadAi('v12:tichubot=schupf'), throwsFormatException);
    expect(() => loadAi('v11:tichu=0.5,tichubot=tichu'), throwsFormatException);
  });

  test('a bot that takes decisions from TichuBot counts as external', () {
    expect(isExternalAiSpec('v11:tichubot=schupf'), isTrue);
    expect(isExternalAiSpec('tichubot'), isTrue);
    expect(isExternalAiSpec('v11'), isFalse);
  });
}

GameSnapshot _snapshot(Map<String, TichuCall> calls) =>
    aiSnapshot(myHand: aiDefaultHand(), tichuCalls: calls);
