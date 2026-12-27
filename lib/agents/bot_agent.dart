import 'dart:async';

import 'package:tichu/agents/bot_turn_rules.dart';
import 'package:tichu/agents/dragon_give_strategy.dart';
import 'package:tichu/agents/endgame_search.dart';
import 'package:tichu/agents/play_policy.dart';
import 'package:tichu/agents/schupf_strategy.dart';
import 'package:tichu/agents/tichu_call_strategy.dart';
import 'package:tichu/agents/wish_strategy.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/player_agent.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/wish_logic.dart';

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
  FutureOr<bool> shouldCallTichu(GameSnapshot snapshot) =>
      partnerCalledTichu(snapshot, playerId)
      ? false
      : tichuCallStrategy.shouldCallTichu(snapshot, playerId);

  @override
  Future<bool> shouldCallTichuBeforeSchupf(GameSnapshot snapshot) async =>
      !partnerCalledTichu(snapshot, playerId) &&
      await tichuCallStrategy.shouldCallTichuBeforeSchupf(snapshot, playerId);

  /// Tichu may be called until the player's first card. The decision waits
  /// for the turn in which the bot plays its first card (while it passes it
  /// keeps the option and sees more of the round).
  @override
  FutureOr<GameAction> selectAction(GameSnapshot snapshot) {
    final turn = _turn(snapshot);
    if (turn is PassAction || !canStillCallTichu(snapshot, playerId)) {
      return turn;
    }
    final call = shouldCallTichu(snapshot);
    return call is bool ? _callOr(call, turn) : _callOrLater(call, turn);
  }

  GameAction _callOr(bool call, GameAction turn) =>
      call ? CallTichuAction(playerId: playerId) : turn;

  Future<GameAction> _callOrLater(Future<bool> call, GameAction turn) async =>
      _callOr(await call, turn);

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
  FutureOr<GameAction> selectTurn(GameSnapshot snapshot) => _turn(snapshot);

  GameAction _turn(GameSnapshot snapshot) {
    final options = botTurnOptions(snapshot, playerId);
    if (options.pass) return PassAction(playerId: playerId);
    final selected = playPolicy.selectTurnOrPass(
      snapshot,
      options.turns,
      snapshot.deck,
      snapshot.hands[playerId] ?? const <Card>[],
      canPass: options.canPass,
    );
    if (selected == null) return PassAction(playerId: playerId);
    return playActionFor(snapshot, selected);
  }

  /// The cards of [turn] in the order the engine logs them
  /// ([compareCards]), which only a full house (its triplet first) is not
  /// generated in.
  static List<Card> loggedCards(TichuTurn turn) =>
      turn.type == TurnType.fullHouse
      ? ([...turn.cards]..sort(compareCards))
      : turn.cards;

  /// [turn] when it is what the engine would read off its cards
  /// ([PlayTurnAction.turn]); null for the Dog, which the generator has as a
  /// single.
  static TichuTurn? engineTurn(TichuTurn turn) =>
      turn.cards.first.face == CardFace.dog ? null : turn;

  /// The action this agent submits for playing [turn]: with the wish when
  /// it plays the Mah Jong. Searches and training rollouts use it to try
  /// every legal turn.
  PlayTurnAction playActionFor(GameSnapshot snapshot, TichuTurn turn) {
    _syncRound(snapshot);
    return PlayTurnAction(
      playerId: playerId,
      cards: loggedCards(turn),
      turn: engineTurn(turn),
      inputWish: holdsFace(turn.cards, CardFace.mahJong)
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
