import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/nn/feature_encoder.dart';
import 'package:tichu/agents/nn/schupf_net.dart';
import 'package:tichu/game/agent_decisions.dart';
import 'package:tichu/game/turn/engine/engine_impl.dart';
import 'package:tichu/headless/headless.dart' as headless;
import 'package:tichu/headless/recorded_games.dart';

import '../agents/mlp_safetensors_fixture.dart';

void main() {
  test('headless help exits without creating output', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'tichu_headless_help_',
    );
    final outputFile = File('${tempDir.path}/should_not_exist.csv');

    try {
      await headless.main(['--help', '--output=${outputFile.path}']);
      expect(outputFile.existsSync(), isFalse);
    } finally {
      await tempDir.delete(recursive: true);
    }
  });

  test('schupf labels: distinct passes drawn from the schupf net', () async {
    final dir = Directory.systemTemp.createTempSync('schupf_labels_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final net = '${dir.path}/net.safetensors';
    File(net).writeAsBytesSync(
      mlpSafetensors(
        [SchupfNet.inputs, SchupfNet.outputs],
        [Float32List(SchupfNet.inputs * SchupfNet.outputs)],
        [Float32List(SchupfNet.outputs)],
      ),
    );
    await headless.main([
      '--seed=1',
      '--rounds=1',
      '--format=bc-jsonl',
      '--skip-play-rows',
      '--schupf-net=$net',
      '--schupf-rollout-rate=1',
      '--schupf-candidates=4',
      '--output=${dir.path}/rows.jsonl',
    ]);
    final rows = [
      for (final line in File('${dir.path}/rows.jsonl').readAsLinesSync())
        if (jsonDecode(line) case {'cands': final List<dynamic> cands})
          cands.map((c) => '$c').toSet(),
    ];
    expect(rows, hasLength(4));
    for (final candidates in rows) {
      expect(candidates, hasLength(4));
    }
  });

  test('headless runner writes a playable log', () async {
    final tempDir = await Directory.systemTemp.createTemp('tichu_headless_');
    final outputFile = File('${tempDir.path}/game.csv');

    try {
      await headless.main([
        '--seed=1',
        '--target-score=50',
        '--output=${outputFile.path}',
      ]);

      final lines = await outputFile.readAsLines();

      expect(lines, isNotEmpty);
      expect(lines.first, startsWith('seq,ts_ms,game_id,round,phase,event,'));
      expect(lines.length, greaterThan(1));

      final header = lines.first.split(',');
      final eventIndex = header.indexOf('event');
      final teamOneRoundIndex = header.indexOf('team_one_round');
      final teamTwoRoundIndex = header.indexOf('team_two_round');

      expect(eventIndex, isNonNegative);
      expect(teamOneRoundIndex, isNonNegative);
      expect(teamTwoRoundIndex, isNonNegative);

      final roundEndRows = lines
          .skip(1)
          .map((line) => line.split(','))
          .where(
            (columns) =>
                columns.length > teamTwoRoundIndex &&
                columns[eventIndex] == 'round_end',
          )
          .toList();

      expect(roundEndRows, isNotEmpty);

      for (final row in roundEndRows) {
        final teamOneRound = int.parse(row[teamOneRoundIndex]);
        final teamTwoRound = int.parse(row[teamTwoRoundIndex]);
        final roundTotal = teamOneRound + teamTwoRound;
        expect(
          roundTotal % 100,
          0,
          reason: 'Round total should be divisible by 100, got $roundTotal',
        );
      }
    } finally {
      await tempDir.delete(recursive: true);
    }
  });

  test('headless runner honors rounds argument', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'tichu_headless_rounds_',
    );
    final outputFile = File('${tempDir.path}/game.csv');

    try {
      await headless.main([
        '--seed=7',
        '--target-score=10000',
        '--rounds=3',
        '--output=${outputFile.path}',
      ]);

      final lines = await outputFile.readAsLines();
      expect(lines, isNotEmpty);

      final header = lines.first.split(',');
      final eventIndex = header.indexOf('event');
      expect(eventIndex, isNonNegative);

      final roundEndCount = lines
          .skip(1)
          .map((line) => line.split(','))
          .where(
            (columns) =>
                columns.length > eventIndex &&
                columns[eventIndex] == 'round_end',
          )
          .length;

      expect(roundEndCount, 3);
    } finally {
      await tempDir.delete(recursive: true);
    }
  });

  test('headless runner stays stable for longer round batches', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'tichu_headless_stability_',
    );
    final outputFile = File('${tempDir.path}/game.csv');

    try {
      await headless.main([
        '--seed=1',
        '--target-score=100000',
        '--rounds=10',
        '--output=${outputFile.path}',
      ]);

      final lines = await outputFile.readAsLines();
      expect(lines, isNotEmpty);

      final header = lines.first.split(',');
      final eventIndex = header.indexOf('event');
      expect(eventIndex, isNonNegative);

      final roundEndCount = lines
          .skip(1)
          .map((line) => line.split(','))
          .where(
            (columns) =>
                columns.length > eventIndex &&
                columns[eventIndex] == 'round_end',
          )
          .length;

      expect(roundEndCount, 10);
    } finally {
      await tempDir.delete(recursive: true);
    }
  });

  test('epsilon exploration only selects legal actions', () async {
    await headless.main([
      '--seed=124',
      '--target-score=100',
      '--episodes=20',
      '--epsilon=1',
      '--format=none',
    ]);
  });

  test(
    'headless bc-jsonl output writes minimal training transitions',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'tichu_headless_bc_jsonl_',
      );
      final outputFile = File('${tempDir.path}/episode.jsonl');

      try {
        await headless.main([
          '--seed=3',
          '--target-score=50',
          '--episodes=2',
          '--format=bc-jsonl',
          '--output=${outputFile.path}',
        ]);

        final lines = await outputFile.readAsLines();
        expect(lines, isNotEmpty);

        final rows = [
          for (final l in lines) jsonDecode(l) as Map<String, dynamic>,
        ];
        // Bookkeeping rows: one episode_end per episode, round_end rows,
        // and logged Tichu / Grand Tichu decisions.
        expect(rows.where((r) => r['episode_end'] == true).length, 2);
        expect(rows.any((r) => r['round_end'] == true), isTrue);
        expect(rows.any((r) => r['call'] == 'grand'), isTrue);
        expect(rows.map((r) => r['episode']).toSet(), {1, 2});

        final first = rows.firstWhere(
          (r) => r.containsKey('legal_play_action_features'),
        );
        expect(first['episode'], isA<int>());
        expect(first['round'], isA<int>());
        expect(first['team'], isA<int>());
        expect(first['state_features'], isA<List<dynamic>>());
        expect((first['state_features'] as List).length, stateFeatureCount);
        expect(first['legal_play_action_features'], isA<List<dynamic>>());
        final legal = first['legal_play_action_features'] as List;
        expect(legal.length, greaterThanOrEqualTo(2));
        expect((legal.first as List).length, actionFeatureCount);
        expect(first['legal_play_chosen_index'], isA<int>());
        final chosen = first['legal_play_chosen_index'] as int;
        expect(chosen, greaterThanOrEqualTo(0));
        expect(chosen, lessThan(legal.length));
      } finally {
        await tempDir.delete(recursive: true);
      }
    },
  );

  test('rollout labelling writes only labelled play rows', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'tichu_headless_uniform_',
    );
    final outputFile = File('${tempDir.path}/rollouts.jsonl');

    try {
      await headless.main([
        '--seed=7',
        '--target-score=50',
        '--episodes=1',
        '--format=bc-jsonl',
        '--rollout-rate=0.3',
        '--output=${outputFile.path}',
      ]);
      final rows = [
        for (final l in await outputFile.readAsLines())
          jsonDecode(l) as Map<String, dynamic>,
      ];
      final labelled = rows.where((r) => r.containsKey('q_rollout'));
      expect(labelled, isNotEmpty);
      expect(
        rows.where((r) => r.containsKey('legal_play_action_features')),
        hasLength(labelled.length),
      );
    } finally {
      await tempDir.delete(recursive: true);
    }
  });

  test('records output holds exactly the game records of bc-jsonl', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'tichu_headless_records_',
    );
    final records = File('${tempDir.path}/records.jsonl');
    final full = File('${tempDir.path}/full.jsonl');
    const run = ['--seed=5', '--target-score=50', '--episodes=2'];

    try {
      await headless.main([
        ...run,
        '--format=records',
        '--output=${records.path}',
      ]);
      await headless.main([
        ...run,
        '--format=bc-jsonl',
        '--record-games',
        '--output=${full.path}',
      ]);
      final lines = await records.readAsLines();
      expect(lines, isNotEmpty);
      expect(lines.every((l) => l.contains('"game_record"')), isTrue);
      expect(
        lines,
        (await full.readAsLines()).where((l) => l.contains('"game_record"')),
      );

      // The first game replays to its recorded results.
      final engine = GameEngineImpl(random: Random(0));
      final state = engine.createGame(gameId: 'r', players: headlessPlayers);
      engine.startGame(state);
      final game = [
        for (final l in lines) jsonDecode(l) as Map<String, dynamic>,
      ].where((r) => r['episode'] == 1).toList();
      expect(game, isNotEmpty);
      for (final (i, record) in game.indexed) {
        dealRecordedRound(engine, state, record, i);
        for (final a in record['actions'] as List<dynamic>) {
          AgentDecisions.next(engine, state);
          engine.applyAction(state, decodeRecordedAction(a as List<dynamic>));
        }
        final score = state.scoreTracker.state;
        expect([score.teamOneRound, score.teamTwoRound], record['result']);
      }
    } finally {
      await tempDir.delete(recursive: true);
    }
  });

  test('records output refuses labelling flags', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'tichu_headless_records_reject_',
    );
    final output = File('${tempDir.path}/records.jsonl');

    try {
      await headless.main([
        '--seed=5',
        '--episodes=1',
        '--format=records',
        '--rollout-rate=0.5',
        '--output=${output.path}',
      ]);
      expect(exitCode, 64);
      expect(output.existsSync(), isFalse);
    } finally {
      exitCode = 0;
      await tempDir.delete(recursive: true);
    }
  });

  test(
    '--ai refuses the schupf-rule flags (its spec has schupf=rule)',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'tichu_headless_ai_schupf_rule_',
      );
      final output = File('${tempDir.path}/out.jsonl');

      try {
        for (final flag in ['--schupf-rule', '--opponent-schupf-rule']) {
          await headless.main([
            '--seed=5',
            '--episodes=1',
            '--ai=heuristic',
            flag,
            '--output=${output.path}',
          ]);
          expect(exitCode, 64, reason: flag);
          expect(output.existsSync(), isFalse);
          exitCode = 0;
        }
      } finally {
        exitCode = 0;
        await tempDir.delete(recursive: true);
      }
    },
  );

  test('headless summary output writes one line per match', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'tichu_headless_summary_',
    );
    final outputFile = File('${tempDir.path}/eval.jsonl');

    try {
      await headless.main([
        '--seed=4',
        '--target-score=50',
        '--episodes=3',
        '--format=summary',
        '--output=${outputFile.path}',
      ]);

      final lines = await outputFile.readAsLines();
      expect(lines.length, 3);
      for (final line in lines) {
        final row = jsonDecode(line) as Map<String, dynamic>;
        expect(row['episode'], isA<int>());
        expect(row['team_one_total'], isA<int>());
        expect(row['team_two_total'], isA<int>());
        expect(row['done'], isA<bool>());
      }
    } finally {
      await tempDir.delete(recursive: true);
    }
  });

  test('--ai plays whole AIs per team, each with its own search', () async {
    final tempDir = await Directory.systemTemp.createTemp('tichu_headless_ai_');
    final outputFile = File('${tempDir.path}/duel.jsonl');
    const value = 'value=test/fixtures/value_transformer_test_net.safetensors';
    try {
      await headless.main([
        '--seed=5',
        '--deal-seed=5',
        '--target-score=50',
        '--episodes=1',
        '--format=summary',
        '--output=${outputFile.path}',
        '--ai=value-search:$value,cards=6,budget=8,leaf=2',
        '--opponent-ai=heuristic',
      ]);
      final row = jsonDecode((await outputFile.readAsLines()).single) as Map;
      expect(row['done'], isTrue);
    } finally {
      await tempDir.delete(recursive: true);
    }
  });

  test('--ai records name the AI of every seat', () async {
    final tempDir = await Directory.systemTemp.createTemp('tichu_headless_ai_');
    final outputFile = File('${tempDir.path}/records.jsonl');
    try {
      await headless.main([
        '--seed=5',
        '--deal-seed=5',
        '--target-score=50',
        '--episodes=1',
        '--format=records',
        '--swap-teams',
        '--output=${outputFile.path}',
        '--ai=heuristic',
        '--opponent-ai=heuristic:schupf=rule',
      ]);
      final lines = await outputFile.readAsLines();
      expect(lines, isNotEmpty);
      for (final l in lines) {
        expect((jsonDecode(l) as Map)['ais'], [
          'heuristic:schupf=rule',
          'heuristic',
          'heuristic:schupf=rule',
          'heuristic',
        ]);
      }
    } finally {
      await tempDir.delete(recursive: true);
    }
  });

  test('--ai refuses the single-net flags', () async {
    await headless.main([
      '--ai=v10',
      '--nn-policy=assets/bots/tichu_q_v10.safetensors',
      '--format=none',
    ]);
    expect(exitCode, 64);
    exitCode = 0;
  });

  test('--opponent-ai alone plays the policy flags against that AI', () async {
    final tempDir = await Directory.systemTemp.createTemp('tichu_headless_ai_');
    final outputFile = File('${tempDir.path}/records.jsonl');
    try {
      await headless.main([
        '--seed=5',
        '--deal-seed=5',
        '--target-score=50',
        '--episodes=1',
        '--format=records',
        '--output=${outputFile.path}',
        '--nn-policy=assets/bots/tichu_q_v10.safetensors',
        '--policy-temperature=5',
        '--opponent-ai=heuristic',
      ]);
      final lines = await outputFile.readAsLines();
      expect(lines, isNotEmpty);
      for (final l in lines) {
        expect((jsonDecode(l) as Map)['ais'], [
          'policy',
          'heuristic',
          'policy',
          'heuristic',
        ]);
      }
    } finally {
      await tempDir.delete(recursive: true);
    }
  });

  test('--opponent-ai alone refuses the opponent flags', () async {
    await headless.main([
      '--opponent-ai=v10',
      '--opponent-policy=assets/bots/tichu_q_v10.safetensors',
      '--format=none',
    ]);
    expect(exitCode, 64);
    exitCode = 0;
  });
}
