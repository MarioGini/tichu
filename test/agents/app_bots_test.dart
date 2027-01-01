import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/app_bots.dart';
import 'package:tichu/agents/bot_schupf.dart';
import 'package:tichu/game/engine.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/record/game_record.dart';
import 'package:tichu/game/record/recording_game_engine.dart';
import 'package:tichu/game/turn/hand.dart';
import 'package:tichu/game/turn/tichu_data.dart';

import '../utils/test_bots.dart';
import 'ai_test_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('loads once: every caller awaits the same load', () {
    // main starts the load and the home screen awaits it before a game.
    expect(identical(AppBots.load(), AppBots.load()), isTrue);
  });

  test('loads the bundled play policy and makes legal moves', () async {
    await AppBots.load();
    // The shipped bots, in place of the tests' (flutter_test_config.dart).
    expect(AppBots.current, isNot(same(testBots)));
    expect(AppBots.current.schupfNet, isNotNull);
    expect(AppBots.current.tichuActor, isNotNull);
    expect(AppBots.current.grandActor, isNotNull);
    expect(AppBots.bots.schupfNet, isNotNull, reason: 'the default schupf');

    final hand = [
      Card(CardFace.two, CardColor.red),
      Card(CardFace.five, CardColor.blue),
      Card(CardFace.king, CardColor.green),
    ];
    final agent = AppBots.current.build(aiSelf);
    final action = await agent.selectTurn(aiSnapshot(myHand: hand));
    expect(action, isA<PlayTurnAction>());
    final played = (action as PlayTurnAction).cards.single;
    expect(hand.any((c) => c.face == played.face), isTrue);
  });

  test('a schupf option changed in a game holds from its next round', () async {
    // The loaded nets, without the search (no play is needed).
    await AppBots.load();
    final loaded = AppBots.current;
    AppBots.current = loaded.withEndgameSearch(null);
    addTearDown(() {
      AppBots.current = loaded;
      AppBots.schupf = BotSchupf.learned;
    });
    AppBots.schupf = BotSchupf.learned;
    final engine = _PhoenixEngine();
    final runtime = AppBots.matchRuntime(engine: engine);
    await runtime.setAutomatedActionDelay(Duration.zero);
    final id = await runtime.createGame([
      for (var seat = 0; seat < 4; seat++)
        GamePlayer(
          id: 'p$seat',
          name: '$seat',
          seat: seat,
          type: seat == 0 ? PlayerType.human : PlayerType.automated,
        ),
    ]);

    /// The card the bot at seat 2 passes its human partner.
    Future<CardFace> partnerCard() async {
      await runtime.submitAction(
        id,
        const GrandTichuDecisionAction(playerId: 'p0', call: false),
      );
      return engine.state.schupf[2]!.toPartner.face;
    }

    await runtime.startGame(id);
    for (final rule in [BotSchupf.bestToPartner, BotSchupf.twoHighCardsOdd]) {
      await partnerCard();
      // Mid-round: the pass of this round is made, the next one follows.
      AppBots.schupf = rule;
      await runtime.startNewRound(id);
      expect(await partnerCard(), CardFace.phoenix, reason: rule.name);
      await runtime.startNewRound(id);
    }
    expect(engine.record!.botDescription, contains('from round'));
    await runtime.disposeGame(id);
  });
}

/// Deals seat 2 the hand of a real game: the Phoenix its only high card,
/// next to two Kings. Its first eight cards are low: no Grand Tichu, after
/// which it would keep the Phoenix.
class _PhoenixEngine extends RecordingGameEngine {
  _PhoenixEngine() : super(random: Random(1), botDescription: AppBots.describe);

  late GameEngineState state;
  GameRecord? get record => recordFor(state.gameId);

  @override
  GameEngineState createGame({
    required String gameId,
    required List<GamePlayer> players,
    int targetScore = 1000,
  }) {
    state = super.createGame(
      gameId: gameId,
      players: players,
      targetScore: targetScore,
    );
    _deal(state);
    return state;
  }

  @override
  void startNewRound(GameEngineState state) {
    super.startNewRound(state);
    _deal(state);
  }

  void _deal(GameEngineState state) {
    Card c(CardFace face, CardColor color) => Card(face, color);
    final hand = [
      c(CardFace.three, CardColor.blue),
      c(CardFace.five, CardColor.red),
      c(CardFace.ten, CardColor.blue),
      c(CardFace.three, CardColor.black),
      c(CardFace.nine, CardColor.blue),
      c(CardFace.six, CardColor.blue),
      c(CardFace.two, CardColor.blue),
      c(CardFace.seven, CardColor.red),
      c(CardFace.jack, CardColor.green),
      c(CardFace.queen, CardColor.blue),
      c(CardFace.king, CardColor.black),
      c(CardFace.king, CardColor.green),
      Card(CardFace.mahJong, CardColor.special),
      Card(CardFace.phoenix, CardColor.special),
    ];
    bool held(Card a) =>
        hand.any((b) => a.face == b.face && a.color == b.color);
    final rest = [
      for (final cards in [...state.hands, ...state.reserved])
        for (final card in cards)
          if (!held(card)) card,
    ];
    for (var seat = 0; seat < 4; seat++) {
      final cards = seat == 2 ? hand : rest.take(14).toList();
      if (seat != 2) rest.removeRange(0, 14);
      state.hands[seat] = Hand(cards.take(8));
      state.reserved[seat] = Hand(cards.skip(8));
    }
  }
}
