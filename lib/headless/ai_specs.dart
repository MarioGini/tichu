import 'dart:io';
import 'dart:math';

import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/halving_search.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/nn/play_transformer.dart';
import 'package:tichu/agents/nn/schupf_net.dart';
import 'package:tichu/agents/nn/tichu_call_actor.dart';
import 'package:tichu/agents/nn/value_transformer.dart';
import 'package:tichu/agents/rule_schupf_strategy.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/agents/tichu_ai.dart';
import 'package:tichu/agents/tichu_call_strategy.dart';
import 'package:tichu/headless/external_ai.dart';
import 'package:tichu/headless/hybrid_ai.dart';

/// The AIs a duel can name (`headless --ai=SPEC --opponent-ai=SPEC`):
///
/// - `heuristic`: the hand-written bot, no search.
/// - `v10`: the former bot: play net v10, schupf v5, heuristic calls, the
///   belief endgame search over the last `maxCards` (12) cards with full
///   rollouts ([ShippedBots.endgameSearch]).
/// - `v12`: the app's bot ([ShippedBots.config]): the PPO play net, the
///   schupf net, learned calls, the search of [ShippedBots.search]. It takes
///   v11's options in place of its own nets and settings.
/// - `v11`: the former bot ([ShippedBots.v11]): play net v10, the 2+HC
///   Odd passes, the value search of [ShippedBots.valueSearch] with the
///   value net [ShippedBots.valueAsset].
/// - `value-search:value=PATH[,leaf=N][,cards=N][,budget=N]`: v11 with
///   the value net at PATH (a value transformer or an MLP value net) and,
///   where given, other settings: the search over the last `cards` cards,
///   its rollouts cut after `leaf` actions, `budget` rollouts per decision
///   (defaults: v11's, [ShippedBots.valueSearch]). With `play=PATH` the
///   transformer play net at PATH (`rl/play/play_train.py`) chooses the plays
///   and is the search's prior; the rollouts keep v10's play net. It reads
///   the card locations of the belief net it carries, whatever `belief=`
///   the search uses.
///
/// `v10`, `v11` and `value-search` take `prior=points|z`: the halving
/// search reads the play net's scores as points (the AI's own) or
/// standardised within each decision ([PriorScale.standardized]), and
/// `pw=W`: the prior's weight (points per point or per standard
/// deviation; the AI's own: 1). They also take `tichu=X`: call Small Tichu at
/// strength X instead of [DefaultTichuCallStrategy.strengthThreshold]
/// (lower calls more; it also sets which hands the rule pass treats as
/// Tichu hands).
///
/// They also take `tichu-actor=PATH` and `grand-actor=PATH`: the Tichu and
/// Grand Tichu calls of a learned call policy (`rl/ppo/call_actor.py`)
/// instead of the heuristic's.
///
/// v11 and v12 take `budget=N`: rollouts per searched play
/// ([EndgameSearch.halvingBudget]).
///
/// They also take `cw=N,cl=W,cb=B`: the Tichu decision is played out in N
/// worlds with and without the call, and calls when the mean advantage plus
/// W times the call actor's logit plus B is positive
/// ([EndgameSearch.callWorlds]; 0: the actor alone).
///
/// They also take `schupf-net=PATH`: pass with the [SchupfNet] at PATH, free
/// to pass any card (its search reads no partner's promise).
///
/// Each takes `schupf=rule|net`: it passes with the hand-written
/// [RuleSchupfStrategy] (2+HC Odd, Fuegi's opponent order; its search
/// reads the partner's promise) or with schupf v5. By default the AI's own: v11 and
/// value-search pass by the rule, v10 and heuristic do not. The searching
/// AIs take `net=PATH`: the play net at PATH (a Q net of
/// `rl/play/rollout_loop.py`) instead of [ShippedBots.v11PlayPolicyAsset], as
/// policy, search prior and rollout policy; and `belief=PATH`: the belief net at PATH
/// weights the search's worlds instead of [ShippedBots.beliefAsset] (bots with
/// the schupf net) or [ShippedBots.ruleBeliefAsset] (the others), and
/// `sampler=sequential|matched|structured`: how the search deals its worlds
/// from the belief ([EndgameSearch.sampler]; by default the AI's own: v11's
/// is `structured`, v10's `sequential`; `structured` needs a belief net
/// with structure heads, else it is `matched`).
///
/// Bots of other projects, through their bridges ([ExternalAi], set up by
/// `tool/external/setup.sh` under `build/external` or `$TICHU_EXTERNAL_DIR`):
///
/// - `dave-orr[:bot=NAME]`: a bot of github.com/dave-orr/Tichu-ai, by
///   default `best` (its strongest: since Dec 2026 `dnet2`, one self-play
///   net for every decision, no search).
/// - `tichubot[:model=NAME]`: a model of github.com/yDiffraction/TichuBot,
///   by default `ppo_r4_2800` (its strongest).
///
/// `v11:...,tichubot=PART+PART...` is that v11 with TichuBot making the
/// named decisions ([HybridAi], [HybridPart]: `schupf`, `grand`, `tichu`,
/// `ours`, `theirs`, `quiet`), to price each part of the bot. With TichuBot's
/// `schupf` the search expects no 2+HC Odd promise from the partner.
///
/// A new AI with nets of its own gets a name here and its own [TichuAi].
const aiSpecHelp =
    'heuristic | v10 | v11 | v12 | '
    'value-search:value=PATH[,play=PATH][,leaf=N][,cards=N][,budget=N] '
    '(each with [:|,]schupf=rule|net, all but heuristic with net=PATH, belief=PATH, '
    'sampler=sequential|matched|structured, prior=points|z, pw=W, tichu=X, cw=N, cl=W, cb=B, '
    'tichu-actor=PATH, grand-actor=PATH and schupf-net=PATH; '
    'v11 also tichubot=PART+PART: TichuBot makes those decisions) | '
    'dave-orr[:bot=NAME] | tichubot[:model=NAME] (external bots)';

/// Whether [spec] names a bot of another project ([ExternalAi]), or one that
/// takes decisions from it ([HybridAi]).
bool isExternalAiSpec(String spec) {
  final (name, options) = _split(spec);
  return const {'dave-orr', 'tichubot'}.contains(name) ||
      options.containsKey('tichubot');
}

/// Loads the AI named by [spec] (see [aiSpecHelp]); the scorers run the
/// play and schupf nets and [transformerEncoder] the transformers' encoder
/// layers (the native kernels; null = Dart); [onSearched]
/// receives the decisions its search makes. With [callSampling] its
/// learned call actors (`tichu-actor`, `grand-actor`) draw their calls
/// ([BotConfig.callSampling]: PPO on the calls of a whole AI).
TichuAi loadAi(
  String spec, {
  PrefixScorerFactory? playScorer,
  ColumnScorerFactory? schupfScorer,
  bool simd = false,
  TokenEncoderFactory? transformerEncoder,
  void Function(SearchedDecision decision)? onSearched,
  Random? callSampling,
}) {
  final (name, options) = _split(spec);
  if (options.remove('tichubot') case final String text) {
    if (name != 'v11') {
      throw FormatException('$spec: tichubot= is an option of v11 only');
    }
    final parts = hybridParts(spec, text);
    if (parts.contains(HybridPart.schupf)) {
      if (options.containsKey('schupf-net')) {
        throw FormatException('$spec: TichuBot decides the schupf');
      }
      options['schupf'] = 'net';
    }
    if (parts.contains(HybridPart.tichu)) {
      // The Tichu question is TichuBot's: the bot itself never calls.
      if (options.containsKey('tichu') || options.containsKey('tichu-actor')) {
        throw FormatException('$spec: TichuBot decides the Tichu calls');
      }
      options['tichu'] = '1000';
    }
    final rest = [for (final e in options.entries) '${e.key}=${e.value}'];
    return HybridAi(
      spec,
      loadAi(
        rest.isEmpty ? name : '$name:${rest.join(',')}',
        playScorer: playScorer,
        schupfScorer: schupfScorer,
        simd: simd,
        transformerEncoder: transformerEncoder,
        onSearched: onSearched,
        callSampling: callSampling,
      ),
      _tichuBot(spec),
      parts,
    );
  }
  // v12 is v11's machinery with its own nets and prior ([ShippedBots.config]).
  if (name == 'v12') {
    if (!options.containsKey('schupf')) {
      options.putIfAbsent('schupf-net', () => ShippedBots.schupfNetAsset);
    }
    if (!options.containsKey('tichu')) {
      options.putIfAbsent('tichu-actor', () => ShippedBots.tichuActorAsset);
    }
    options
      ..putIfAbsent('net', () => ShippedBots.playPolicyAsset)
      ..putIfAbsent('grand-actor', () => ShippedBots.grandActorAsset)
      ..putIfAbsent('prior', () => 'z')
      ..putIfAbsent('pw', () => '${ShippedBots.search.priorWeight}')
      ..putIfAbsent('budget', () => '${ShippedBots.search.halvingBudget}')
      ..putIfAbsent('cw', () => '${ShippedBots.search.callWorlds}')
      ..putIfAbsent('cl', () => '${ShippedBots.search.callLogitWeight}')
      ..putIfAbsent('cb', () => '${ShippedBots.search.callBias}');
  }
  // null: the AI's own (v11 passes by the rule).
  final ruleSchupf = switch (options['schupf']) {
    null => null,
    'net' => false,
    'rule' => true,
    final other => throw FormatException(
      '$spec: schupf=$other (known: rule, net)',
    ),
  };
  final sampler = switch (options['sampler']) {
    null => null,
    'sequential' => WorldSampler.sequential,
    'matched' => WorldSampler.matched,
    'structured' => WorldSampler.structured,
    final other => throw FormatException(
      '$spec: sampler=$other (known: sequential, matched, structured)',
    ),
  };
  final priorScale = switch (options['prior']) {
    null => null,
    'points' => PriorScale.points,
    'z' => PriorScale.standardized,
    final other => throw FormatException(
      '$spec: prior=$other (known: points, z)',
    ),
  };
  final priorWeightText = options['pw'];
  final priorWeight = priorWeightText == null
      ? null
      : double.tryParse(priorWeightText) ??
            (throw FormatException(
              '$spec: pw=$priorWeightText is not a number',
            ));
  double? number(String key) {
    final text = options[key];
    if (text == null) return null;
    return double.tryParse(text) ??
        (throw FormatException('$spec: $key=$text is not a number'));
  }

  final tichuText = options['tichu'];
  final calls = tichuText == null
      ? const DefaultTichuCallStrategy()
      : DefaultTichuCallStrategy(
          tichuThreshold:
              double.tryParse(tichuText) ??
              (throw FormatException(
                '$spec: tichu=$tichuText is not a number',
              )),
        );
  // The shipped play net with [search]; it passes by the rule
  // ([ShippedBots.v11]) or with schupf v5.
  BotConfig plain(EndgameSearch search, {required bool rule}) {
    final play = _net(options['net'] ?? ShippedBots.v11PlayPolicyAsset);
    final withSampler = search.copyWith(
      sampler: sampler,
      priorScale: priorScale,
      priorWeight: priorWeight,
      halvingBudget: number('budget')?.toInt(),
      callWorlds: number('cw')?.toInt(),
      callLogitWeight: number('cl'),
      callBias: number('cb'),
    );
    if (ruleSchupf ?? rule) {
      return ShippedBots.v11(
        play: play,
        search: withSampler,
        calls: calls,
        simdInference: simd,
        playScorer: playScorer,
      );
    }
    return BotConfig(
      play: play,
      schupf: _net(ShippedBots.schupfAsset),
      schupfExtended: ShippedBots.schupfExtended,
      calls: calls,
      simdInference: simd,
      playScorer: playScorer,
      schupfScorer: schupfScorer,
      endgameSearch: withSampler,
    );
  }

  TichuCallActor? actor(String key) => switch (options[key]) {
    null => null,
    final path => TichuCallActor.fromBytes(File(path).readAsBytesSync()),
  };
  BotConfig shipped(EndgameSearch search, {required bool rule}) {
    final bot = plain(search, rule: rule).withCallActors(
      tichu: actor('tichu-actor'),
      grand: actor('grand-actor'),
      sampling: callSampling,
    );
    final schupfNet = options['schupf-net'];
    if (schupfNet == null) return bot;
    if (ruleSchupf != null) {
      throw FormatException(
        '$spec: schupf= and schupf-net= exclude each other',
      );
    }
    return bot.withSchupfNet(SchupfNet(_net(schupfNet).network));
  }

  // The belief reads the passes: each schupf has its own.
  BeliefModel belief() => BeliefModel(
    _net(
      options['belief'] ??
          (options.containsKey('schupf-net')
              ? ShippedBots.beliefAsset
              : ShippedBots.ruleBeliefAsset),
    ).network,
  );
  int option(String key, int fallback) {
    final text = options[key];
    if (text == null) return fallback;
    return int.tryParse(text) ??
        (throw FormatException('$spec: $key=$text is not a number'));
  }

  switch (name) {
    case 'heuristic':
      _expectOptions(spec, options, const {'schupf'});
      return BotAi(spec, BotConfig(ruleSchupf: ruleSchupf ?? false));
    case 'v10':
      _expectOptions(spec, options, const {
        'schupf',
        'schupf-net',
        'net',
        'belief',
        'sampler',
        'prior',
        'pw',
        'cw',
        'cl',
        'cb',
        'tichu',
        'tichu-actor',
        'grand-actor',
      });
      return BotAi(
        spec,
        shipped(ShippedBots.endgameSearch, rule: false),
        belief: belief(),
        onSearched: onSearched,
      );
    case 'v11' || 'v12':
      _expectOptions(spec, options, const {
        'schupf',
        'schupf-net',
        'net',
        'belief',
        'sampler',
        'prior',
        'budget',
        'pw',
        'cw',
        'cl',
        'cb',
        'tichu',
        'tichu-actor',
        'grand-actor',
      });
      return _valueSearch(
        spec,
        shipped(ShippedBots.valueSearch, rule: true),
        valuePath: ShippedBots.valueAsset,
        belief: belief(),
        transformerEncoder: transformerEncoder,
        onSearched: onSearched,
      );
    case 'value-search':
      _expectOptions(spec, options, const {
        'value',
        'play',
        'net',
        'leaf',
        'cards',
        'budget',
        'schupf',
        'schupf-net',
        'belief',
        'sampler',
        'prior',
        'pw',
        'cw',
        'cl',
        'cb',
        'tichu',
        'tichu-actor',
        'grand-actor',
      });
      final value = options['value'];
      if (value == null) {
        throw FormatException('$spec: value-search needs value=PATH');
      }
      const v11 = ShippedBots.valueSearch;
      return _valueSearch(
        spec,
        shipped(
          v11.copyWith(
            maxCards: option('cards', v11.maxCards),
            halvingBudget: option('budget', v11.halvingBudget),
            leafAfter: option('leaf', ShippedBots.valueLeafAfter),
          ),
          rule: true,
        ),
        valuePath: value,
        playPath: options['play'],
        belief: belief(),
        transformerEncoder: transformerEncoder,
        onSearched: onSearched,
      );
    case 'dave-orr':
      _expectOptions(spec, options, const {'bot'});
      final dir = '${_externalDir()}/Tichu-ai';
      final executable = _installed(
        '$dir/target/release/examples/tichu_bridge',
      );
      requireBuiltFrom(
        File('$dir/examples/tichu_bridge.rs'),
        File(_installed('tool/external/dave_orr/tichu_bridge.rs')),
      );
      return ExternalAi(
        spec,
        executable: executable,
        arguments: ['--bot', options['bot'] ?? 'best'],
        workingDirectory: dir,
      );
    case 'tichubot':
      _expectOptions(spec, options, const {'model'});
      return _tichuBot(spec, model: options['model']);
    default:
      throw FormatException('unknown AI "$name" (known: $aiSpecHelp)');
  }
}

/// The parts named in [text] (`schupf+grand`), for [spec]'s `tichubot=`.
Set<HybridPart> hybridParts(String spec, String text) => {
  for (final part in text.split('+'))
    HybridPart.values.asNameMap()[part] ??
        (throw FormatException(
          '$spec: tichubot=$part (known: '
          '${HybridPart.values.map((p) => p.name).join(', ')})',
        )),
};

ExternalAi _tichuBot(String name, {String? model}) {
  final dir = '${_externalDir()}/TichuBot';
  return ExternalAi(
    name,
    executable: _installed('$dir/.venv/bin/python'),
    arguments: [
      _installed('tool/external/tichubot_bridge.py'),
      '--model',
      model ?? 'ppo_r4_2800',
    ],
    workingDirectory: dir,
  );
}

/// The value search: [search]'s bots, its rollouts finished by the value
/// net at [valuePath]; with [playPath] the transformer play net there
/// chooses the plays (the rollouts keep [search]'s play net), with the
/// belief net it carries.
TichuAi _valueSearch(
  String spec,
  BotConfig search, {
  required String valuePath,
  String? playPath,
  required BeliefModel belief,
  TokenEncoderFactory? transformerEncoder,
  void Function(SearchedDecision decision)? onSearched,
}) {
  final playNet = playPath == null
      ? null
      : PlayTransformer.fromSafetensorsBytes(
          File(playPath).readAsBytesSync(),
          encoder: transformerEncoder,
        );
  return BotAi(
    spec,
    playNet == null
        ? search
        : search.withPlayStrategy(
            (playerId) => TransformerPlayStrategy(playNet, playerId),
          ),
    rollouts: search,
    belief: belief,
    value: loadLeafEvaluator(
      File(valuePath).readAsBytesSync(),
      encoder: transformerEncoder,
    ),
    onSearched: onSearched,
  );
}

(String, Map<String, String>) _split(String spec) {
  final colon = spec.indexOf(':');
  if (colon < 0) return (spec, {});
  final options = <String, String>{};
  for (final part in spec.substring(colon + 1).split(',')) {
    final eq = part.indexOf('=');
    if (eq <= 0) throw FormatException('$spec: "$part" is not key=value');
    options[part.substring(0, eq)] = part.substring(eq + 1);
  }
  return (spec.substring(0, colon), options);
}

void _expectOptions(
  String spec,
  Map<String, String> options,
  Set<String> known,
) {
  final unknown = options.keys.where((k) => !known.contains(k));
  if (unknown.isNotEmpty) {
    throw FormatException('$spec: unknown options ${unknown.join(', ')}');
  }
}

/// Where `tool/external/setup.sh` put the external projects.
/// [path] made absolute; relative paths are from the repository root,
/// where headless runs.
String _installed(String path) {
  final file = File(path).absolute;
  if (!file.existsSync()) {
    throw FormatException(
      '${file.path} not found: run tool/external/setup.sh, and headless '
      'from the repository root',
    );
  }
  return file.path;
}

/// Refuses a bridge built from [built] when that is not [source], this
/// repository's bridge: the bridge changed since `tool/external/setup.sh`
/// built it (the script copies the source next to the build), and a stale
/// bridge plays by the old rules.
void requireBuiltFrom(File built, File source) {
  if (!built.existsSync() ||
      built.readAsStringSync() != source.readAsStringSync()) {
    throw FormatException(
      '${built.path} is not ${source.path}: the bridge changed since it was '
      'built, run tool/external/setup.sh again',
    );
  }
}

String _externalDir() =>
    Directory(Platform.environment['TICHU_EXTERNAL_DIR'] ?? 'build/external')
        .absolute
        .path;

LoadedNet _net(String path) =>
    LoadedNet.fromBytes(File(path).readAsBytesSync());
