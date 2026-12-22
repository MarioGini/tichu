import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/agents/app_bots.dart';
import 'package:tichu/agents/bot_agent.dart';
import 'package:tichu/game/auto_pass.dart';
import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/game_match.dart';
import 'package:tichu/game/game_play_controller.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/last_hand.dart';
import 'package:tichu/game/player_view_hands.dart';
import 'package:tichu/game/record/game_record.dart' show cardLabels;
import 'package:tichu/game/scoring/score_tracker.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/wish_logic.dart';
import 'package:tichu/profile/game_history.dart';
import 'package:tichu/profile/game_history_store.dart';
import 'package:tichu/profile/game_options.dart';
import 'package:tichu/screens/game/round_summary_screen.dart';
import 'package:tichu/screens/game/schupf_selection.dart';
import 'package:tichu/screens/game/widgets/bomb_overlay.dart';
import 'package:tichu/screens/game/widgets/game_board.dart';
import 'package:tichu/screens/game/widgets/grand_tichu_banner.dart';
import 'package:tichu/screens/game/widgets/keyboard_help_overlay.dart';
import 'package:tichu/screens/game/widgets/last_hand_view.dart';
import 'package:tichu/screens/game/widgets/options_dialog.dart';
import 'package:tichu/screens/game/widgets/phoenix_full_house_dialog.dart';
import 'package:tichu/screens/game/widgets/player_hand_area.dart';
import 'package:tichu/screens/game/widgets/round_end_hold_button.dart';
import 'package:tichu/screens/game/widgets/score_bar.dart';
import 'package:tichu/screens/game/widgets/tichu_celebration_overlay.dart';
import 'package:tichu/screens/game/widgets/tichu_out_overlay.dart';
import 'package:tichu/screens/game/widgets/top_bar_button.dart';
import 'package:tichu/screens/game/widgets/wish_dialog.dart';
import 'package:tichu/screens/shared/messages.dart';
import 'package:tichu/screens/shared/table_seats.dart';
import 'package:tichu/screens/shared/team_names.dart';
import 'package:tichu/services/diagnostics/client_log.dart';
import 'package:tichu/services/request_rejected_exception.dart';
import 'package:tichu/services/sound_effects.dart';
import 'package:tichu/widgets/action_bar.dart';
import 'package:tichu/widgets/card_widget.dart';
import 'package:tichu/widgets/opponent_display.dart';
import 'package:tichu/widgets/pending_play_slot.dart';
import 'package:tichu/widgets/trick_display.dart';

part 'parts/game_screen_actions.dart';
part 'parts/game_screen_dialogs.dart';
part 'parts/game_screen_input.dart';
part 'parts/game_screen_logic.dart';
part 'parts/game_screen_round_end.dart';
part 'parts/game_screen_seats.dart';
part 'parts/game_screen_state.dart';
part 'parts/game_screen_suggestion.dart';
part 'parts/game_screen_sync.dart';
part 'parts/game_screen_view.dart';

class GameScreen extends StatefulWidget {
  const GameScreen({
    super.key,
    required this._matchService,
    required this._sessionHandle,
    this.options = const GameOptions(),
    this.optionsStore,
    this.historyStore,
    this.clientLog,
  });
  final GameMatchService _matchService;
  final GameSessionHandle _sessionHandle;

  /// The options the game starts with, as [optionsStore] last saved them.
  final GameOptions options;

  /// Where changes in the options dialog are saved for the next game;
  /// defaults to [SharedPreferencesGameOptionsStore].
  final GameOptionsStore? optionsStore;

  /// Where finished rounds go for the profile's stats; defaults to
  /// [SharedPreferencesGameHistoryStore].
  final GameHistoryStore? historyStore;

  /// Where the screen's diagnostics go (each auto-pass decision); defaults
  /// to [createDefaultClientLog].
  final ClientLog? clientLog;

  @override
  State<GameScreen> createState() => _GameScreenState();
}

class _GameScreenState extends _GameScreenStateBase
    with
        _GameScreenSync,
        _GameScreenSuggestion,
        _GameScreenActions,
        _GameScreenHelpers,
        _GameScreenDialogs,
        _GameScreenRoundEnd,
        _GameScreenInput,
        _GameScreenSeats,
        _GameScreenView {
  @override
  void initState() {
    super.initState();
    _matchService = widget._matchService;
    _sessionHandle = widget._sessionHandle;
    _humanId = _sessionHandle.playerId;
    _selfSeat = _sessionHandle.seat;
    // Move hints come from the same bot the app plays against.
    _suggestionAgent = AppBots.bots.build(_humanId);
    _options = widget.options;
    _optionsStore =
        widget.optionsStore ?? const SharedPreferencesGameOptionsStore();
    SoundEffects.enabled = _options.soundEnabled;
    unawaited(SoundEffects.preload());
    _historyStore = widget.historyStore ?? SharedPreferencesGameHistoryStore();
    _clientLog = widget.clientLog ?? createDefaultClientLog();
    unawaited(_initializeMatch());
  }

  @override
  Widget build(BuildContext context) => _buildTable(context);
}
