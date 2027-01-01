import 'dart:io';
import 'dart:typed_data';

import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/bot_schupf.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/halving_search.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/nn/play_trunk.dart';
import 'package:tichu/agents/nn/schupf_net.dart';
import 'package:tichu/agents/nn/tichu_call_actor.dart';
import 'package:tichu/agents/nn/value_transformer.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/agents/tichu_ai.dart';
import 'package:tichu/headless/external_ai.dart';

/// The AIs a duel can name (`headless --ai=SPEC --opponent-ai=SPEC`):
///
/// `v12`: the app's bot ([ShippedBots]), and with options (`v12:KEY=X,...`)
/// that bot with
///
/// - other nets: `net=PATH` (play net: policy, search prior and rollouts),
///   `schupf-net=PATH`, `tichu-actor=PATH`, `grand-actor=PATH`,
///   `belief=PATH`, `value=PATH` (a value transformer or an MLP value net);
/// - `schupf=rule`: the 2+HC Odd passes ([BotSchupf.twoHighCardsOdd]), whose
///   promise the search reads;
/// - `search=off`: the nets alone, no search and no endgame solver (`cards=0`
///   still solves one-on-one endgames, which takes most of its time);
/// - other search settings ([EndgameSearch]): `budget=N` rollouts per play
///   (1: none, the nets alone), `leaf=N` actions per rollout, `cards=N`: only
///   the last N cards, `sampler=sequential|matched|structured|hands`,
///   `prior=points|z` ([PriorScale]) and `pw=W`, the prior's weight.
///
/// Bots of other projects, through their bridges ([ExternalAi], set up by
/// `tool/external/setup.sh` under `build/external` or `$TICHU_EXTERNAL_DIR`):
///
/// - `dave-orr[:bot=NAME]`: a bot of github.com/dave-orr/Tichu-ai, by
///   default `best` (its strongest: since 31 Dec 2026 `dnet4`, one self-play
///   net for every decision, no search).
/// - `tichubot[:model=NAME]`: a model of github.com/yDiffraction/TichuBot,
///   by default `ppo_r4_2800` (its strongest).
/// - `rumoschilling`: the released net of github.com/rumoschilling/tichubot.
/// - `tate-kwon94[:level=3|4|5|6]`: the search bot of
///   github.com/Tate-kwon94/tichu, by default level 3 (0.95 s of search per
///   play; levels 4 to 6 take 3.8 s, 6 is its strongest).
///
/// A new AI with nets of its own gets a name here and its own [TichuAi].
const aiSpecHelp =
    'v12[:net=PATH][,schupf-net=PATH][,tichu-actor=PATH][,grand-actor=PATH]'
    '[,belief=PATH][,value=PATH][,schupf=rule][,search=off][,budget=N]'
    '[,leaf=N][,cards=N]'
    '[,sampler=sequential|matched|structured|hands]'
    '[,prior=points|z][,pw=W] | '
    'dave-orr[:bot=NAME] | tichubot[:model=NAME] | rumoschilling | '
    'tate-kwon94[:level=3|4|5|6] (external bots)';

/// Whether [spec] names a bot of another project ([ExternalAi]).
bool isExternalAiSpec(String spec) => const {
  'dave-orr',
  'tichubot',
  'rumoschilling',
  'tate-kwon94',
}.contains(_split(spec).$1);

/// Loads the AI named by [spec] (see [aiSpecHelp]); [playScorer] runs the
/// play net, [playTrunk] the state part of a deep one and [transformerEncoder] the transformers' encoder layers (the
/// native kernels; null = Dart).
TichuAi loadAi(
  String spec, {
  PrefixScorerFactory? playScorer,
  TrunkRunnerFactory? playTrunk,
  bool simd = false,
  TokenEncoderFactory? transformerEncoder,
}) {
  final (name, options) = _split(spec);
  switch (name) {
    case 'v12':
      return _v12(
        spec,
        options,
        playScorer: playScorer,
        playTrunk: playTrunk,
        simd: simd,
        transformerEncoder: transformerEncoder,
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
      final dir = '${_externalDir()}/TichuBot';
      return ExternalAi(
        spec,
        executable: _installed('$dir/.venv/bin/python'),
        arguments: [
          _installed('tool/external/tichubot_bridge.py'),
          '--model',
          options['model'] ?? 'ppo_r4_2800',
        ],
        workingDirectory: dir,
      );
    case 'rumoschilling':
      _expectOptions(spec, options, const {});
      final dir = '${_externalDir()}/rumoschilling';
      return ExternalAi(
        spec,
        executable: _installed('$dir/.venv/bin/python'),
        arguments: [_installed('tool/external/rumoschilling_bridge.py')],
        workingDirectory: dir,
      );
    case 'tate-kwon94':
      _expectOptions(spec, options, const {'level'});
      final dir = '${_externalDir()}/tate-kwon94';
      return ExternalAi(
        spec,
        executable: 'node',
        arguments: [
          _installed('tool/external/tate_kwon94_bridge.js'),
          '--level=${options['level'] ?? '3'}',
        ],
        workingDirectory: File(_installed('$dir/server.js')).parent.path,
      );
    default:
      throw FormatException('unknown AI "$name" (known: $aiSpecHelp)');
  }
}

/// The app's bot with [options] in place of its own nets and settings.
TichuAi _v12(
  String spec,
  Map<String, String> options, {
  PrefixScorerFactory? playScorer,
  TrunkRunnerFactory? playTrunk,
  required bool simd,
  TokenEncoderFactory? transformerEncoder,
}) {
  _expectOptions(spec, options, const {
    'net',
    'schupf-net',
    'tichu-actor',
    'grand-actor',
    'belief',
    'value',
    'schupf',
    'search',
    'budget',
    'leaf',
    'cards',
    'sampler',
    'prior',
    'pw',
  });
  // The value of an option, null without it.
  T? read<T>(String key, T? Function(String text) parse) =>
      switch (options[key]) {
        null => null,
        final text =>
          parse(text) ?? (throw FormatException('$spec: bad $key=$text')),
      };
  Uint8List net(String key, String asset) =>
      File(options[key] ?? asset).readAsBytesSync();

  final shipped = ShippedBots.config(
    play: LoadedNet.fromBytes(net('net', ShippedBots.playPolicyAsset)),
    schupfNet: SchupfNet(
      LoadedNet.fromBytes(net('schupf-net', ShippedBots.schupfNetAsset))
          .network,
    ),
    tichuActor: TichuCallActor.fromBytes(
      net('tichu-actor', ShippedBots.tichuActorAsset),
    ),
    grandActor: TichuCallActor.fromBytes(
      net('grand-actor', ShippedBots.grandActorAsset),
    ),
    search: ShippedBots.valueSearch.copyWith(
      halvingBudget: read('budget', int.tryParse),
      leafAfter: read('leaf', int.tryParse),
      maxCards: read('cards', int.tryParse),
      sampler: read('sampler', (t) => WorldSampler.values.asNameMap()[t]),
      priorScale: read(
        'prior',
        (t) => const {
          'points': PriorScale.points,
          'z': PriorScale.standardized,
        }[t],
      ),
      priorWeight: read('pw', double.tryParse),
    ),
    simdInference: simd,
    playScorer: playScorer,
    playTrunk: playTrunk,
  );
  final bot = shipped.withSchupf(
    read('schupf', (t) => t == 'rule' ? BotSchupf.twoHighCardsOdd : null) ??
        BotSchupf.learned,
  );
  if (read('search', (t) => t == 'off' ? true : null) ?? false) {
    const ofSearch = {
      'belief',
      'value',
      'budget',
      'leaf',
      'cards',
      'sampler',
      'prior',
      'pw',
    };
    final unused = options.keys.where(ofSearch.contains);
    if (unused.isNotEmpty) {
      throw FormatException('$spec: search=off has no ${unused.join(', ')}');
    }
    return BotAi(spec, bot.withEndgameSearch(null));
  }
  return BotAi(
    spec,
    bot,
    belief: BeliefModel.fromSafetensorsBytes(
      net('belief', ShippedBots.beliefAsset),
      encoder: transformerEncoder,
    ),
    value: loadLeafEvaluator(
      net('value', ShippedBots.valueAsset),
      encoder: transformerEncoder,
    ),
  );
}

(String, Map<String, String>) _split(String spec) {
  final colon = spec.indexOf(':');
  if (colon < 0) return (spec, const {});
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
