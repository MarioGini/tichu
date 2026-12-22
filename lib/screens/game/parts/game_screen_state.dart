part of '../game_screen.dart';

/// All mutable state of the game screen. The part-file mixins below build on
/// this class; members they share with each other are declared here.
abstract class _GameScreenStateBase extends State<GameScreen> {
  late final String _humanId;
  late final GameMatchService _matchService;
  late final GameSessionHandle _sessionHandle;
  late final GamePlayController _playController = GamePlayController();
  late final GameHistoryStore _historyStore;
  late final ClientLog _clientLog;

  /// The last auto-pass log entry, so repeated views of one decision are
  /// logged once.
  String? _lastAutoPassLog;
  StreamSubscription<GameMatchView>? _matchSubscription;
  PlayerSnapshot? _snapshot;
  int? _selfSeat;
  int _matchRevision = 0;
  int _clientActionCounter = 0;

  List<Card> _hand = [];
  final Set<int> _selectedIndexes = <int>{};
  List<Card> _trickCards = <Card>[];
  String? _dragonGiveKey;
  TichuTurn? _dragonGiveTurn;
  String? _gameId;
  int _lastDialogRoundNumber = 0;

  /// Set while the finished round's table stays up before the round
  /// summary; completed when the player presses "Continue to score"
  /// ([RoundEndHoldButton]).
  Completer<void>? _roundEndHold;

  /// The round summary on screen; it stays up after "Start next round"
  /// until the next round is dealt (see [_closeRoundSummaryOnNewRound]).
  Route<void>? _roundSummaryRoute;

  /// Names of the other players who have not pressed "Start next round"
  /// yet, for the waiting round summary.
  final ValueNotifier<List<String>> _awaitingNextRound = ValueNotifier(
    const [],
  );

  /// The Tichu caller who just went out first; shown until its overlay ends.
  ({Celebration celebration, bool isPositive})? _tichuOutEvent;
  int _tichuOutEventId = 0;

  /// Completes when the running Tichu / match overlay has ended; the round
  /// end waits for it.
  Completer<void>? _tichuOutDone;

  /// While a Tichu / match celebration plays, no one plays: the table takes
  /// no input and the bots' turns wait.
  bool get _celebrating => _tichuOutEvent != null;

  /// Whether the bomb overlay is running.
  bool _bombShowing = false;
  int _bombEventId = 0;
  bool _dragonGiveDialogOpen = false;
  bool _grandTichuDialogOpen = false;
  bool _wishDialogOpen = false;
  CardFace? _defaultWishFaceFromSchupf;
  int _defaultWishRoundNumber = 0;
  String? _lastAutoConfirmKey;
  late GameOptions _options;
  late final GameOptionsStore _optionsStore;
  bool _aiSuggestionSelectionOwned = false;

  /// The cards picked for the schupf so far.
  SchupfSelection _schupf = const SchupfSelection();
  List<Card> _schupfSentCards = <Card>[];
  Timer? _autoConfirmTimer;
  Timer? _autoPassTimer;
  final math.Random _autoPassRandom = math.Random();

  /// Whether the hand keeps its turn highlight just after an auto-pass, and
  /// the timer that ends it.
  bool _autoPassHighlight = false;
  Timer? _autoPassHighlightTimer;

  /// Whether the player's own pass or play is on its way: until it lands,
  /// a view may still show their turn, and no auto-pass may follow it.
  /// Only moves count: any other action of theirs (confirming a bot's move,
  /// calling Tichu) leaves the turn to auto-pass, and nothing would check
  /// again when it lands.
  bool _ownMoveInFlight = false;
  bool _schupfAckPending = false;

  bool _grandTichuSelectNo = true;
  int? _schupfCursorIndex;

  /// Card of the hand the keyboard cursor is on in the play phase; `null`
  /// until the player moves it with the arrow keys or picks a card by rank.
  int? _handCursorIndex;

  /// The see-through keyboard help over the table, toggled with `.
  bool _showKeyboardHelp = false;
  final FocusNode _keyboardFocusNode = FocusNode();
  late final BotAgent _suggestionAgent;
  int _aiSuggestionRequestId = 0;

  /// Applies [options] now and keeps them for the next game.
  void _updateOptions(GameOptions options) {
    setState(() => _options = options);
    SoundEffects.enabled = options.soundEnabled;
    AppBots.schupf = options.botSchupf;
    unawaited(_optionsStore.save(options));
  }

  @override
  void dispose() {
    unawaited(_matchSubscription?.cancel());
    final gameId = _gameId;
    if (gameId != null) {
      // Best effort: a host that is gone (or offline) cannot be told.
      unawaited(
        _matchService
            .leaveMatch(gameId, accessToken: _sessionHandle.accessToken)
            .catchError((Object _) {}, test: (e) => e is Exception),
      );
    }
    _autoConfirmTimer?.cancel();
    _autoPassTimer?.cancel();
    _autoPassHighlightTimer?.cancel();
    _keyboardFocusNode.dispose();
    _awaitingNextRound.dispose();
    super.dispose();
  }

  /// Whether the player still has to pass their cards.
  bool _isSchupfing(PlayerSnapshot snapshot) =>
      snapshot.phase == GamePhase.schupf &&
      !snapshot.schupfCompletedPlayers.contains(_humanId);

  // ── Implemented by the part-file mixins ─────────────────────────────────
  Future<void> _acknowledgeRoundSummary();
  Future<void> _acknowledgeSchupfReceipts();
  bool _canPass(PlayerSnapshot snapshot);
  bool _canPlayAny(PlayerSnapshot snapshot);
  bool _canPlaySelected(PlayerSnapshot snapshot);
  void _clearAiSuggestionSelection();
  void _clearSelection();
  void _clearSchupfSlot(SchupfSlot slot);
  Future<void> _confirmOpponentTurn();
  Future<void> _declareTichu();
  KeyEventResult _handleKeyEvent(KeyEvent event);
  void _handleTurnEffects(TichuTurn? previous, TichuTurn? current);
  bool get _hasKeyboard;
  Future<void> _maybeApplyAiSuggestion(PlayerSnapshot snapshot);
  void _maybeAutoConfirmOpponentTurn(PlayerSnapshot snapshot);
  void _maybeAutoPass(PlayerSnapshot snapshot);
  void _endCelebration();
  void _maybeAutoSelectFinisher(PlayerSnapshot snapshot);
  void _maybeShowDragonGiveDialog(PlayerSnapshot snapshot);
  void _maybeShowRoundCompleteDialog(PlayerSnapshot snapshot);
  void _closeRoundSummaryOnNewRound(PlayerSnapshot snapshot);
  void _endRoundEndHold();
  void _maybeShowTichuOut(
    List<String> previousFinishOrder,
    PlayerSnapshot snapshot,
  );
  Future<void> _pass();
  Future<void> _playBomb();
  Future<void> _playSelected();
  GamePlayer? _playerForRelativeSeat(PlayerSnapshot? snapshot, int seatOffset);
  Future<CardFace?> _promptWish({CardFace? defaultWish});
  Future<TichuTurn?> _promptPhoenixFullHouse(List<TichuTurn> readings);
  void _requestKeyboardFocus();
  TichuTurn? _resolveSelectedTurn(PlayerSnapshot snapshot);
  List<Card> _selectedCards();
  int _localTeam(PlayerSnapshot? snapshot);

  /// Lets the bots wait [GameOptions.opponentDelaySeconds] between moves.
  Future<void> _applyOpponentDelay();
  void _setSchupfSlot(SchupfSlot slot, Card card);
  bool _shouldShowGrandTichuDecision(PlayerSnapshot snapshot);
  Future<void> _showOptionsDialog();
  void _showSnack(String message);
  Future<void> _submitGameAction(GameAction action);
  Future<void> _submitGrandTichuDecision(bool call);
  Future<void> _submitSchupf();
  void _syncSchupfCursor();
  void _toggleSelect(int index);
}
