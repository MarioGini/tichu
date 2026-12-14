import 'dart:io';

import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/nn/play_transformer.dart';
import 'package:tichu/agents/nn/value_transformer.dart';
import 'package:tichu/agents/rule_schupf_strategy.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/agents/tichu_ai.dart';

/// The AIs a duel can name (`headless --ai=SPEC --opponent-ai=SPEC`):
///
/// - `heuristic`: the hand-written bot, no search.
/// - `v10`: the shipped bot ([ShippedBots]): play net v10, schupf v5,
///   heuristic calls, the belief endgame search over the last
///   `maxCards` (12) cards with full rollouts.
/// - `v11`: the v10 nets with the value search of [ShippedBots.valueSearch]
///   and the value net [ShippedBots.valueAsset].
/// - `value-search:value=PATH[,leaf=N][,cards=N][,budget=N]`: v11 with
///   the value net at PATH (a value transformer or an MLP value net) and,
///   where given, other settings: the search over the last `cards` cards,
///   its rollouts cut after `leaf` actions, `budget` rollouts per decision
///   (defaults: v11's, [ShippedBots.valueSearch]). With `play=PATH` the
///   transformer play net at PATH (`rl/play_train.py`) chooses the plays
///   and is the search's prior; the rollouts keep v10's play net. Its
///   inputs take the card locations of the belief net at
///   `play-belief=PATH` (the one it was trained with; default: the
///   search's belief).
///
/// Each takes `schupf=rule`: it passes with the hand-written
/// [RuleSchupfStrategy] (2+HC Odd, Odd Left) instead of schupf v5, and its
/// search reads the partner's promise (`schupf=net`, the default, keeps
/// v5). The searching AIs take `belief=PATH`: the belief net at PATH
/// weights the search's worlds instead of [ShippedBots.beliefAsset], and
/// `sampler=sequential|matched|structured`: how the search deals its worlds
/// from the belief ([EndgameSearch.sampler]; by default the AI's own: v11's
/// is `structured`, v10's `sequential`; `structured` needs a belief net
/// with structure heads, else it is `matched`).
///
/// A new AI with nets of its own gets a name here and its own [TichuAi].
const aiSpecHelp =
    'heuristic | v10 | v11 | '
    'value-search:value=PATH[,play=PATH[,play-belief=PATH]][,leaf=N]'
    '[,cards=N][,budget=N] '
    '(each with [:|,]schupf=rule|net, all but heuristic with belief=PATH '
    'and sampler=sequential|matched|structured)';

/// Loads the AI named by [spec] (see [aiSpecHelp]); the scorers run the
/// play and schupf nets and [transformerEncoder] the transformers' encoder
/// layers (the native kernels; null = Dart); [onSearched]
/// receives the decisions its search makes.
TichuAi loadAi(
  String spec, {
  PrefixScorerFactory? playScorer,
  ColumnScorerFactory? schupfScorer,
  bool simd = false,
  TokenEncoderFactory? transformerEncoder,
  void Function(SearchedDecision decision)? onSearched,
}) {
  final (name, options) = _split(spec);
  final ruleSchupf = switch (options['schupf']) {
    null || 'net' => false,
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
  BotConfig shipped(EndgameSearch search) => BotConfig(
    play: _net(ShippedBots.playPolicyAsset),
    schupf: _net(ShippedBots.schupfAsset),
    ruleSchupf: ruleSchupf,
    schupfExtended: ShippedBots.schupfExtended,
    simdInference: simd,
    playScorer: playScorer,
    schupfScorer: schupfScorer,
    endgameSearch: search.copyWith(sampler: sampler),
  );
  BeliefModel belief() =>
      BeliefModel(_net(options['belief'] ?? ShippedBots.beliefAsset).network);
  int option(String key, int fallback) {
    final text = options[key];
    if (text == null) return fallback;
    return int.tryParse(text) ??
        (throw FormatException('$spec: $key=$text is not a number'));
  }

  switch (name) {
    case 'heuristic':
      _expectOptions(spec, options, const {'schupf'});
      return BotAi(spec, BotConfig(ruleSchupf: ruleSchupf));
    case 'v10':
      _expectOptions(spec, options, const {'schupf', 'belief', 'sampler'});
      return BotAi(
        spec,
        shipped(ShippedBots.endgameSearch),
        belief: belief(),
        onSearched: onSearched,
      );
    case 'v11':
      _expectOptions(spec, options, const {'schupf', 'belief', 'sampler'});
      return _valueSearch(
        spec,
        shipped(ShippedBots.valueSearch),
        valuePath: ShippedBots.valueAsset,
        belief: belief(),
        transformerEncoder: transformerEncoder,
        onSearched: onSearched,
      );
    case 'value-search':
      _expectOptions(spec, options, const {
        'value',
        'play',
        'leaf',
        'cards',
        'budget',
        'schupf',
        'belief',
        'play-belief',
        'sampler',
      });
      final value = options['value'];
      if (value == null) {
        throw FormatException('$spec: value-search needs value=PATH');
      }
      const v11 = ShippedBots.valueSearch;
      return _valueSearch(
        spec,
        shipped(
          EndgameSearch(
            maxCards: option('cards', v11.maxCards),
            solveOneOnOne: v11.solveOneOnOne,
            beliefWorlds: v11.beliefWorlds,
            halvingBudget: option('budget', v11.halvingBudget),
            priorWeight: v11.priorWeight,
            minZ: v11.minZ,
            leafAfter: option('leaf', ShippedBots.valueLeafAfter),
            sampler: v11.sampler,
          ),
        ),
        valuePath: value,
        playPath: options['play'],
        playBelief: switch (options['play-belief']) {
          final String path => BeliefModel(_net(path).network),
          null => null,
        },
        belief: belief(),
        transformerEncoder: transformerEncoder,
        onSearched: onSearched,
      );
    default:
      throw FormatException('unknown AI "$name" (known: $aiSpecHelp)');
  }
}

/// The value search: [search]'s bots, its rollouts finished by the value
/// net at [valuePath]; with [playPath] the transformer play net there
/// chooses the plays (the rollouts keep [search]'s play net), with
/// [playBelief]'s card locations as inputs ([belief] when null).
TichuAi _valueSearch(
  String spec,
  BotConfig search, {
  required String valuePath,
  String? playPath,
  BeliefModel? playBelief,
  required BeliefModel belief,
  TokenEncoderFactory? transformerEncoder,
  void Function(SearchedDecision decision)? onSearched,
}) {
  final playNet = playPath == null
      ? null
      : PlayTransformer.fromSafetensorsBytes(
          File(playPath).readAsBytesSync(),
          belief: playBelief ?? belief,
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

LoadedNet _net(String path) =>
    LoadedNet.fromBytes(File(path).readAsBytesSync());
