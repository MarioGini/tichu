part of '../game_screen.dart';

/// The table the player's move was made on, to tell when it landed.
class _OwnMove {
  _OwnMove({required this.handSize, required this.onTurn});

  final int handSize;

  /// False for a bomb out of turn.
  final bool onTurn;

  bool hasLanded(PlayerSnapshot snapshot, String playerId) =>
      snapshot.hand.length != handSize ||
      (onTurn && snapshot.currentPlayerId != playerId);
}

/// All mutable state of the game screen. The part-file mixins below build on
/// this class; members they share with each other are declared here.
abstract class _GameScreenStateBase extends State<GameScreen> {
  late final String _humanId;
  late final GameMatchService _matchService;
  late final GameSessionHandle _sessionHandle;
  final GamePlayController _playController = const GamePlayController();
  final GameHistoryStore _historyStore = SharedPreferencesGameHistoryStore();
  late final ClientLog _clientLog;

  /// The last auto-pass log entry, so repeated views of one decision are
  /// logged once.
  String? _lastAutoPassLog;
  StreamSubscription<GameMatchView>? _matchSubscription;
  PlayerSnapshot? _snapshot;
  int? _selfSeat;

  /// Views that wait while a person's play is shown at their seat, which
  /// [_personsPlayTimer] ends; the first one holds that play.
  final Queue<GameMatchView> _waitingViews = Queue();
  Timer? _personsPlayTimer;

  /// Until when the other people's screens show this player's latest play
  /// at the seat; a bot's move after it stays up for longer by that much.
  DateTime? _ownPlayShownUntil;

  /// Whether the latest view said a bot took this seat meanwhile.
  bool _seatWasTaken = false;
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

  /// The player's own pass or play that is on its way, null when there is
  /// none. Until a view shows that it landed (or it fails), a view may
  /// still show their turn, and neither a tap nor auto-pass sends another:
  /// on a bad connection both would arrive.
  /// Only moves count: any other action of theirs (confirming a bot's move,
  /// calling Tichu) leaves the turn to auto-pass, and nothing would check
  /// again when it lands.
  _OwnMove? _ownMove;
  bool get _ownMoveInFlight => _ownMove != null;
  bool _schupfAckPending = false;

  bool _grandTichuSelectNo = true;
  int? _schupfCursorIndex;

  /// Card of the hand the keyboard cursor is on in the play phase; `null`
  /// until the player moves it with the arrow keys or picks a card by rank.
  int? _handCursorIndex;

  /// The see-through keyboard help over the table, toggled with `.
  bool _showKeyboardHelp = false;
  final FocusNode _keyboardFocusNode = FocusNode();

  /// Move hints come from the same bot the app plays against.
  late final BotAgent _suggestionAgent = AppBots.bots.build(_selfSeat!);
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
    _personsPlayTimer?.cancel();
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
  void _announceCall(TichuCall call);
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
    List<int> previousFinishOrder,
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
  Duration get _opponentDelay;
  void _setSchupfSlot(SchupfSlot slot, Card card);
  bool _shouldShowGrandTichuDecision(PlayerSnapshot snapshot);
  Future<void> _showOptionsDialog();
  void _showSnack(String message);
  Future<void> _submitGameAction(GameAction action, {int? revision});
  Future<void> _submitGrandTichuDecision(bool call);
  Future<void> _submitSchupf();
  void _syncSchupfCursor();
  void _toggleSelect(int index);
}
