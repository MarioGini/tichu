import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/headless/ai_specs.dart';
import 'package:tichu/headless/hybrid_ai.dart';

import '../agents/smart_ai_test_helpers.dart';

void main() {
  HybridPart part(Map<String, TichuCall> calls) =>
      HybridPart.ofPlay(_snapshot(calls), aiId);

  test('a play belongs to the call on the table, our own first', () {
    expect(part({}), HybridPart.quiet);
    expect(part({leftId: TichuCall.none}), HybridPart.quiet);
    expect(part({aiId: TichuCall.tichu}), HybridPart.ours);
    expect(part({partnerId: TichuCall.grandTichu}), HybridPart.ours);
    expect(part({rightId: TichuCall.tichu}), HybridPart.theirs);
    expect(
      part({leftId: TichuCall.tichu, partnerId: TichuCall.tichu}),
      HybridPart.ours,
    );
  });

  test('tichubot= names the parts TichuBot decides', () {
    expect(hybridParts('x', 'schupf+ours'), {
      HybridPart.schupf,
      HybridPart.ours,
    });
    expect(() => hybridParts('x', 'schupf+wish'), throwsFormatException);
    expect(() => loadAi('v10:tichubot=schupf'), throwsFormatException);
    expect(() => loadAi('v11:tichu=0.5,tichubot=tichu'), throwsFormatException);
  });

  test('a bot that takes decisions from TichuBot counts as external', () {
    expect(isExternalAiSpec('v11:tichubot=schupf'), isTrue);
    expect(isExternalAiSpec('tichubot'), isTrue);
    expect(isExternalAiSpec('v11'), isFalse);
  });
}

GameSnapshot _snapshot(Map<String, TichuCall> calls) =>
    aiSnapshot(myHand: defaultHand(), tichuCalls: calls);
