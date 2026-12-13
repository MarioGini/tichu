import 'dart:io';

import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/leaf_evaluator.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/agents/nn/mlp.dart';
import 'package:tichu/agents/nn/play_transformer.dart';
import 'package:tichu/agents/nn/value_transformer.dart';
import 'package:tichu/agents/partner_convention.dart';
import 'package:tichu/agents/rule_schupf_reading.dart';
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
///   and is the search's prior; the rollouts keep v10's play net.
///
/// Each takes `schupf=rule`: it passes with the hand-written
/// [RuleSchupfStrategy] (2+HC Odd, Odd Left) instead of schupf v5, and its
/// search reads the partner's pass as the rule's; `schupf=rule-table` reads
/// the opponents' passes too (only right when they pass by the rule as
/// well), `schupf=rule-blind` reads nothing; `schupf=net`, the default,
/// keeps v5; with it, `convention=ternary` (or `2hc-odd`, `parity`) makes
/// v5 pass its best candidate that keeps that partner convention and the
/// search read the partner's promise. And `oracle=1` (research only, it cheats): the search plays
/// in the true deal instead of guessed worlds.
///
/// A new AI with nets of its own gets a name here and its own [TichuAi].
const aiSpecHelp =
    'heuristic | v10 | v11 | '
    'value-search:value=PATH[,play=PATH][,leaf=N][,cards=N][,budget=N] '
    '(each with [:|,]schupf=rule|rule-table|rule-blind|net, '
    'convention=ternary|2hc-odd|parity, oracle=0|1)';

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
    'rule' || 'rule-table' || 'rule-blind' => true,
    final other => throw FormatException(
      '$spec: schupf=$other (known: rule, rule-table, rule-blind, net)',
    ),
  };
  final reading = switch (options['schupf']) {
    'rule-table' => RuleSchupfReading.table,
    'rule-blind' => RuleSchupfReading.none,
    _ => RuleSchupfReading.partner,
  };
  final conventionName = options['convention'];
  final convention = conventionName == null
      ? PartnerConvention.none
      : PartnerConvention.tryParse(conventionName) ??
            (throw FormatException(
              '$spec: convention=$conventionName '
              '(known: 2hc-odd, parity, ternary)',
            ));
  if (ruleSchupf && conventionName != null) {
    throw FormatException('$spec: schupf=rule has its own convention');
  }
  final oracle = switch (options['oracle']) {
    null || '0' => false,
    '1' => true,
    final other => throw FormatException('$spec: oracle=$other (0 or 1)'),
  };
  BotConfig shipped(EndgameSearch search) => BotConfig(
    play: _net(ShippedBots.playPolicyAsset),
    schupf: _net(ShippedBots.schupfAsset),
    ruleSchupf: ruleSchupf,
    ruleSchupfReading: reading,
    partnerConvention: convention,
    schupfExtended: ShippedBots.schupfExtended,
    simdInference: simd,
    playScorer: playScorer,
    schupfScorer: schupfScorer,
    endgameSearch: oracle ? search.copyWith(oracleWorlds: true) : search,
  );
  BeliefModel belief() => BeliefModel(_net(ShippedBots.beliefAsset).network);
  int option(String key, int fallback) {
    final text = options[key];
    if (text == null) return fallback;
    return int.tryParse(text) ??
        (throw FormatException('$spec: $key=$text is not a number'));
  }

  switch (name) {
    case 'heuristic':
      _expectOptions(spec, options, const {'schupf', 'oracle', 'convention'});
      return BotAi(
        spec,
        BotConfig(ruleSchupf: ruleSchupf, ruleSchupfReading: reading),
      );
    case 'v10':
      _expectOptions(spec, options, const {'schupf', 'oracle', 'convention'});
      return BotAi(
        spec,
        shipped(ShippedBots.endgameSearch),
        belief: belief(),
        onSearched: onSearched,
      );
    case 'v11':
      _expectOptions(spec, options, const {'schupf', 'oracle', 'convention'});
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
        'oracle',
        'convention',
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
          ),
        ),
        valuePath: value,
        playPath: options['play'],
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
/// chooses the plays (the rollouts keep [search]'s play net).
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
          belief: belief,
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
