// Renders the game screen with a realistic table (you, a human partner and
// two bots) in a few round states, portrait and landscape, to check the
// seat avatars and badges:
//
//   flutter test tool/ui_preview/seat_scenes_preview_test.dart --update-goldens
//
// Output: tool/ui_preview/out/seats_<device>_<scene>.png (git-ignored).
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/find_turn.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/screens/game/game_screen.dart';
import 'package:tichu/services/local/app_bots.dart';

import '../../test/utils/test_bots.dart';
import '../../test/utils/test_game_fixtures.dart';
import '../../test/utils/test_game_match_service.dart';
import 'phone_screens_test.dart' show expectPreview, fullHand, loadFonts;

List<GamePlayer> _table({required bool humanPartner}) => [
  const GamePlayer(
    id: testHumanId,
    name: 'Mario',
    seat: 0,
    type: PlayerType.human,
  ),
  const GamePlayer(
    id: testOpponentLeftId,
    name: 'Alice',
    seat: 1,
    type: PlayerType.automated,
  ),
  GamePlayer(
    id: testOpponentPartnerId,
    name: humanPartner ? 'Lena' : 'Carol',
    seat: 2,
    type: humanPartner ? PlayerType.human : PlayerType.automated,
  ),
  const GamePlayer(
    id: testOpponentRightId,
    name: 'Bob',
    seat: 3,
    type: PlayerType.automated,
  ),
];

final TichuTurn _pairOfEights = getTurn([
  Card(CardFace.eight, CardColor.red),
  Card(CardFace.eight, CardColor.green),
]);

const devices = <String, (Size, double)>{
  'portrait': (Size(412, 915), 2.625),
  'landscape': (Size(915, 412), 2.625),
};

void main() {
  // The app loads its bots before a game opens; the previews open games
  // directly.
  AppBots.current = testBots;
  setUpAll(loadFonts);

  final scenes = <String, PlayerSnapshot Function()>{
    // Alice to play; partner Lena called Tichu.
    '1_mid_round': () => buildPlayerSnapshot(
      players: _table(humanPartner: true),
      currentPlayerId: testOpponentLeftId,
      hand: fullHand.sublist(0, 8),
      opponentCardCounts: const {
        testOpponentLeftId: 9,
        testOpponentPartnerId: 4,
        testOpponentRightId: 11,
      },
      lastPlayedBy: testOpponentRightId,
      lastPlayedTurn: _pairOfEights,
      deck: DeckState(_pairOfEights, CardFace.none),
      trickPoints: 15,
      scoreState: const ScoreState().copyWith(
        teamOneTotal: 340,
        teamTwoTotal: 285,
        roundNumber: 4,
        tichuCalls: const [
          TichuCall.none,
          TichuCall.none,
          TichuCall.tichu,
          TichuCall.none,
        ],
      ),
    ),
    // Lena went out first, Bob second; your turn.
    '2_players_out': () => buildPlayerSnapshot(
      players: _table(humanPartner: true),
      currentPlayerId: testHumanId,
      hand: fullHand.sublist(0, 5),
      opponentCardCounts: const {
        testOpponentLeftId: 6,
        testOpponentPartnerId: 0,
        testOpponentRightId: 0,
      },
      scoreState: const ScoreState().copyWith(
        teamOneTotal: 340,
        teamTwoTotal: 285,
        roundNumber: 4,
        finishOrder: const [2, 3],
        tichuCalls: const [
          TichuCall.none,
          TichuCall.none,
          TichuCall.tichu,
          TichuCall.none,
        ],
        playerRoundPoints: const [20, 5, 25, 10],
      ),
    ),
    // Solo game: you went out first, three bots left.
    '3_you_out_vs_bots': () => buildPlayerSnapshot(
      players: _table(humanPartner: false),
      currentPlayerId: testOpponentRightId,
      hand: const [],
      opponentCardCounts: const {
        testOpponentLeftId: 7,
        testOpponentPartnerId: 3,
        testOpponentRightId: 12,
      },
      scoreState: const ScoreState().copyWith(
        teamOneTotal: 120,
        teamTwoTotal: 80,
        roundNumber: 2,
        finishOrder: const [0],
        tichuCalls: const [
          TichuCall.tichu,
          TichuCall.none,
          TichuCall.none,
          TichuCall.grandTichu,
        ],
      ),
    ),
    // Your own Grand Tichu, on your turn.
    '4_own_grand': () => buildPlayerSnapshot(
      players: _table(humanPartner: false),
      currentPlayerId: testHumanId,
      hand: fullHand,
      scoreState: const ScoreState().copyWith(
        tichuCalls: const [
          TichuCall.grandTichu,
          TichuCall.none,
          TichuCall.none,
          TichuCall.none,
        ],
      ),
    ),
    // Round over: the last hand below its player's seat.
    for (final (name, last) in [
      ('left', testOpponentLeftId),
      ('partner', testOpponentPartnerId),
      ('right', testOpponentRightId),
      ('own', testHumanId),
    ])
      '5_last_hand_$name': () => buildRoundEndSnapshot(last: last),
    '6_last_hand_long': () => buildRoundEndSnapshot(
      last: testOpponentRightId,
      cards: fullHand.sublist(0, 12),
    ),
  };

  for (final device in devices.entries) {
    for (final scene in scenes.entries) {
      testWidgets('${device.key} ${scene.key}', (tester) async {
        final backend = FakeGameMatchService();
        await expectPreview(
          tester,
          device.value,
          GameScreen(
            matchService: backend,
            sessionHandle: backend.sessionHandle,
          ),
          'seats_${device.key}_${scene.key}',
          show: () => backend.emit(scene.value()),
        );
      });
    }
  }
}
