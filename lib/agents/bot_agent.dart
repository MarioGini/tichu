import 'package:tichu/agents/bot_turn_rules.dart';
import 'package:tichu/agents/dragon_give_strategy.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/nn/tichu_call_actor.dart';
import 'package:tichu/agents/play_policy.dart';
import 'package:tichu/agents/schupf_strategy.dart';
import 'package:tichu/agents/tichu_call_strategy.dart';
import 'package:tichu/agents/wish_strategy.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/player_agent.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// A bot: each decision comes from its own component, so any of them can
/// be a learned one.
///
/// - plays and passes: [playPolicy] (a play net), within the hard rules of
///   `botTurnOptions`;
/// - Tichu and Grand Tichu calls: [tichuCallStrategy] (never after the
///   partner called);
/// - the schupf: [schupfStrategy];
/// - the Mah Jong wish: [wishStrategy];
/// - the Dragon gift: [dragonGiveStrategy].
///
/// Bots are built by `BotConfig.build`.
class BotAgent extends PlayerAgent {
  @override
  final String playerId;

  final PlayPolicy playPolicy;
  final TichuCallStrategy tichuCallStrategy;
  final SchupfStrategy schupfStrategy;
  final WishStrategy wishStrategy;
  final DragonGiveStrategy dragonGiveStrategy;

  /// Decision-time endgame search (run by the driver, which can fork the
  /// game: see `EndgameSearcher`); null = play the policy's move as is.
  final EndgameSearch? endgameSearch;

  /// This round's own schupf (the wish reads it), and its round.
  SchupfAction? _lastSchupf;
  int _lastSchupfRoundNumber = 0;

  BotAgent(
    this.playerId, {
    required this.playPolicy,
    this.endgameSearch,
    this.tichuCallStrategy = const DefaultTichuCallStrategy(),
    this.schupfStrategy = const DefaultSchupfStrategy(),
    this.wishStrategy = const DefaultWishStrategy(),
    this.dragonGiveStrategy = const DefaultDragonGiveStrategy(),
  });

  // ---------------------------------------------------------------------------
  // Tichu / Grand Tichu
  // ---------------------------------------------------------------------------

  @override
  Future<bool> shouldCallGrandTichu(GameSnapshot snapshot) async =>
      !partnerCalledTichu(snapshot, playerId) &&
      await tichuCallStrategy.shouldCallGrandTichu(snapshot, playerId);

  @override
  Future<bool> shouldCallTichu(GameSnapshot snapshot) async =>
      !partnerCalledTichu(snapshot, playerId) &&
      await tichuCallStrategy.shouldCallTichu(snapshot, playerId);

  @override
  Future<bool> shouldCallTichuBeforeSchupf(GameSnapshot snapshot) async =>
      !partnerCalledTichu(snapshot, playerId) &&
      await tichuCallStrategy.shouldCallTichuBeforeSchupf(snapshot, playerId);

  /// Whether calling Tichu is open: [canStillCallTichu], and the partner
  /// has not called.
  bool mayCallTichu(GameSnapshot snapshot) =>
      canStillCallTichu(snapshot, playerId) &&
      !partnerCalledTichu(snapshot, playerId);

  /// The Tichu call actor's logit; null when no actor makes the calls.
  double? tichuLogit(GameSnapshot snapshot) => switch (tichuCallStrategy) {
    final PolicyTichuCallStrategy policy => policy.tichuLogit(
      snapshot,
      playerId,
    ),
    _ => null,
  };

  /// The Grand Tichu call actor's logit; null when no actor makes the calls.
  double? grandLogit(GameSnapshot snapshot) => switch (tichuCallStrategy) {
    final PolicyTichuCallStrategy policy => policy.grandLogit(
      snapshot,
      playerId,
    ),
    _ => null,
  };

  /// Tichu may be called until the player's first card. The decision waits
  /// for the turn in which the bot plays its first card (while it passes it
  /// keeps the option and sees more of the round).
  @override
  Future<GameAction> selectAction(GameSnapshot snapshot) async {
    if (!canStillCallTichu(snapshot, playerId)) return selectTurn(snapshot);
    final turn = await selectTurn(snapshot);
    if (turn is PassAction) return turn;
    if (await shouldCallTichu(snapshot)) {
      return CallTichuAction(playerId: playerId);
    }
    return turn;
  }

  // ---------------------------------------------------------------------------
  // Schupfen
  // ---------------------------------------------------------------------------

  @override
  Future<SchupfAction> selectSchupfCards(GameSnapshot snapshot) async {
    _syncRound(snapshot);
    final action = await schupfStrategy.selectSchupfCards(snapshot, playerId);
    _lastSchupf = action;
    return action;
  }

  // ---------------------------------------------------------------------------
  // Play
  // ---------------------------------------------------------------------------

  @override
  Future<GameAction> selectTurn(GameSnapshot snapshot) async {
    final options = botTurnOptions(snapshot, playerId);
    if (options.pass) return PassAction(playerId: playerId);
    final selected = playPolicy.selectTurnOrPass(
      snapshot,
      options.turns,
      snapshot.deck,
      List<Card>.from(snapshot.hands[playerId] ?? const <Card>[]),
      canPass: options.canPass,
    );
    if (selected == null) return PassAction(playerId: playerId);
    return playActionFor(snapshot, selected);
  }

  /// The action this agent submits for playing [turn]: with the wish when
  /// it plays the Mah Jong. Searches and training rollouts use it to try
  /// every legal turn.
  PlayTurnAction playActionFor(GameSnapshot snapshot, TichuTurn turn) {
    _syncRound(snapshot);
    return PlayTurnAction(
      playerId: playerId,
      // A mutable copy: the engine sorts the cards it parses.
      cards: List<Card>.from(turn.cards),
      inputWish: turn.cards.any((c) => c.face == CardFace.mahJong)
          ? wishStrategy.selectWish(
              snapshot,
              playerId,
              List<Card>.from(snapshot.hands[playerId] ?? const <Card>[]),
              snapshot.deck,
              passed: _lastSchupf,
            )
          : CardFace.none,
    );
  }

  // ---------------------------------------------------------------------------
  // Dragon
  // ---------------------------------------------------------------------------

  @override
  int selectDragonGive(GameSnapshot snapshot) =>
      dragonGiveStrategy.selectDragonGive(snapshot, playerId);

  void _syncRound(GameSnapshot snapshot) {
    if (_lastSchupfRoundNumber != snapshot.scoreState.roundNumber) {
      _lastSchupfRoundNumber = snapshot.scoreState.roundNumber;
      _lastSchupf = null;
    }
  }
}
