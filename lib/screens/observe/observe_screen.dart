import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/game_snapshot.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/game/record/game_record.dart';
import 'package:tichu/game/scoring/score_state.dart';
import 'package:tichu/game/turn/rules.dart';
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/screens/observe/observe_controller.dart';
import 'package:tichu/screens/shared/messages.dart';
import 'package:tichu/services/records/default_game_record_store.dart';
import 'package:tichu/services/supabase/supabase_app_client.dart';
import 'package:tichu/services/supabase/supabase_game_record_store.dart';
import 'package:tichu/theme/team_colors.dart';
import 'package:tichu/widgets/card_widget.dart';
import 'package:tichu/widgets/game_gradient_background.dart';
import 'package:tichu/widgets/overlapping_card_row.dart';
import 'package:tichu/widgets/player_state_frame.dart';

part 'observe_widgets.dart';

/// Watch four bots play, one move at a time. Every hand is face up; the
/// move a bot has chosen is shown (its cards lifted) until Continue.
class ObserveScreen extends StatefulWidget {
  const ObserveScreen({super.key, this.controller});

  /// Injected in tests; otherwise the screen creates (and disposes) one.
  final ObserveController? controller;

  @override
  State<ObserveScreen> createState() => _ObserveScreenState();
}

class _ObserveScreenState extends State<ObserveScreen> {
  late final ObserveController _controller =
      widget.controller ??
      ObserveController(
        // Watched games go to Supabase so they can be discussed later by id;
        // builds without a Supabase project fall back to local files.
        store: supabaseConfigured
            ? SupabaseGameRecordStore()
            : createDefaultGameRecordStore(),
      );
  final FocusNode _focus = FocusNode(debugLabel: 'observe');

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onChanged);
    // Normally done on home already (then a no-op).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(CardWidget.precacheCardAssets(context));
    });
    if (_controller.gameId == null) unawaited(_controller.start());
  }

  @override
  void dispose() {
    _controller.removeListener(_onChanged);
    if (widget.controller == null) _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.arrowRight) {
      unawaited(_controller.continueGame());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _copy(String text, String what) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    showMessage(context, '$what copied');
  }

  Future<void> _showRecordInfo() async {
    final id = _controller.gameId;
    if (id == null) return;
    final logs = _controller.record?.roundLogs;
    final round = logs == null || logs.isEmpty ? null : logs.last;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Game record'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Game ID'),
            SelectableText(id, style: const TextStyle(fontFamily: 'monospace')),
            if (round != null) ...[
              const SizedBox(height: 12),
              Text('Round ${round.round} ID'),
              SelectableText(
                round.id,
                style: const TextStyle(fontFamily: 'monospace'),
              ),
            ],
            const SizedBox(height: 12),
            const Text('Saved to'),
            SelectableText(
              _controller.recordLocation ?? 'not saved',
              style: const TextStyle(fontFamily: 'monospace'),
            ),
            const SizedBox(height: 4),
            Text(_uploadStatus().$2),
            const SizedBox(height: 12),
            const Text('Refer to moves by the # number shown above the table.'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => unawaited(_copy(id, 'Game ID')),
            child: const Text('Copy ID'),
          ),
          if (round != null)
            TextButton(
              onPressed: () => unawaited(_copy(round.id, 'Round ID')),
              child: const Text('Copy round ID'),
            ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  /// Icon and text describing where the record is being saved.
  (IconData, String) _uploadStatus() {
    final store = _controller.store;
    if (store is! SupabaseGameRecordStore) {
      return (
        Icons.save_outlined,
        'Saved locally (this build has no Supabase project configured)',
      );
    }
    final error = store.lastError;
    if (error != null) return (Icons.cloud_off, 'Upload failed: $error');
    if (store.lastSavedAt == null) {
      return (Icons.cloud_upload_outlined, 'Uploading to Supabase…');
    }
    return (Icons.cloud_done_outlined, 'Saved to Supabase');
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = _controller.snapshot;
    final record = _controller.record;
    final score = snapshot?.scoreState;
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Scaffold(
        appBar: AppBar(
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Watch AI'),
              if (score != null)
                Text(
                  'Round ${score.roundNumber} · '
                  'Team 1 ${score.teamOneTotal} : ${score.teamTwoTotal} Team 2',
                  style: Theme.of(context).textTheme.labelMedium,
                ),
            ],
          ),
          actions: [
            if (record != null) ...[
              IconButton(
                tooltip: 'Copy game ID',
                icon: const Icon(Icons.tag),
                onPressed: () => unawaited(_copy(record.id, 'Game ID')),
              ),
              IconButton(
                tooltip: 'Copy full record (JSON)',
                icon: const Icon(Icons.copy_all),
                onPressed: () => unawaited(
                  _copy(
                    const JsonEncoder.withIndent('  ').convert(record.toJson()),
                    'Record',
                  ),
                ),
              ),
              IconButton(
                tooltip: _uploadStatus().$2,
                icon: Icon(_uploadStatus().$1),
                onPressed: () => unawaited(_showRecordInfo()),
              ),
              IconButton(
                tooltip: 'Record info',
                icon: const Icon(Icons.info_outline),
                onPressed: () => unawaited(_showRecordInfo()),
              ),
            ],
          ],
        ),
        body: GameGradientBackground(
          child: SafeArea(
            child: snapshot == null || record == null
                ? const Center(child: CircularProgressIndicator())
                : Column(
                    children: [
                      Expanded(
                        child: _ObserveTable(
                          snapshot: snapshot,
                          record: record,
                        ),
                      ),
                      _ControlBar(controller: _controller),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}
