import 'package:material_ui/material_ui.dart';

/// The welcome and invite cards, the quick match / vs AI / create / join
/// buttons and the Watch AI link.
class HomeStartPanel extends StatelessWidget {
  const HomeStartPanel({
    super.key,
    required this.showWelcome,
    this.inviteCode,
    required this.onAcceptInvite,
    required this.onDismissInvite,
    required this.nameController,
    required this.onNameChanged,
    required this.onNameSubmitted,
    required this.showSolo,
    required this.canAct,
    required this.isBusy,
    required this.onQuickMatch,
    required this.onPlaySolo,
    required this.onObserve,
    required this.onCreate,
    required this.onJoinWithCode,
  });

  /// Whether to ask for the player's name (first launch).
  final bool showWelcome;

  /// The game an invite link asks to join; null hides the invite card.
  final String? inviteCode;
  final VoidCallback onAcceptInvite;
  final VoidCallback onDismissInvite;
  final TextEditingController nameController;
  final ValueChanged<String> onNameChanged;

  /// The player confirmed the name in the welcome card (ignored while it
  /// is empty).
  final VoidCallback onNameSubmitted;
  final bool showSolo;
  final bool canAct;
  final bool isBusy;

  /// Joins the fullest open public game, or opens a new one.
  final VoidCallback onQuickMatch;
  final VoidCallback onPlaySolo;
  final VoidCallback onObserve;
  final VoidCallback onCreate;
  final VoidCallback onJoinWithCode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showWelcome) ...[
          _WelcomeCard(
            controller: nameController,
            onChanged: onNameChanged,
            onSubmitted: onNameSubmitted,
          ),
          const SizedBox(height: 16),
        ],
        if (inviteCode case final code?) ...[
          _InviteCard(
            code: code,
            canJoin: canAct,
            onJoin: onAcceptInvite,
            onDismiss: onDismissInvite,
          ),
          const SizedBox(height: 16),
        ],
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: canAct ? onQuickMatch : null,
                style: FilledButton.styleFrom(
                  backgroundColor: colorScheme.secondary,
                  foregroundColor: Colors.black87,
                  minimumSize: const Size.fromHeight(_buttonHeight),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  shape: _buttonShape,
                  textStyle: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                icon: isBusy
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2.5),
                      )
                    : const Icon(Icons.bolt),
                label: const Text('Quick match'),
              ),
            ),
            if (showSolo) ...[
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: canAct ? onPlaySolo : null,
                  style: _secondaryButtonStyle,
                  icon: const Icon(Icons.smart_toy_outlined),
                  label: const Text('Play vs AI'),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: canAct ? onCreate : null,
                style: _secondaryButtonStyle,
                icon: const Icon(Icons.add_circle_outline),
                label: const Text('Create game'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: canAct ? onJoinWithCode : null,
                style: _secondaryButtonStyle,
                icon: const Icon(Icons.pin_outlined),
                label: const Text('Join with code'),
              ),
            ),
          ],
        ),
        if (showSolo)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Center(
              child: TextButton.icon(
                onPressed: isBusy ? null : onObserve,
                style: TextButton.styleFrom(foregroundColor: Colors.white70),
                icon: const Icon(Icons.visibility_outlined, size: 18),
                label: const Text('Watch AI play'),
              ),
            ),
          ),
      ],
    );
  }

  /// All four main buttons have this size and shape; only the colour
  /// marks Quick match.
  static const double _buttonHeight = 52;
  static final OutlinedBorder _buttonShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(14),
  );

  ButtonStyle get _secondaryButtonStyle => OutlinedButton.styleFrom(
    foregroundColor: Colors.white,
    backgroundColor: Colors.black.withValues(alpha: 0.18),
    side: const BorderSide(color: Colors.white24),
    minimumSize: const Size.fromHeight(_buttonHeight),
    padding: const EdgeInsets.symmetric(horizontal: 10),
    shape: _buttonShape,
  );
}

/// Asks a new player for the name the other players see.
class _WelcomeCard extends StatelessWidget {
  const _WelcomeCard({
    required this.controller,
    required this.onChanged,
    required this.onSubmitted,
  });

  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final VoidCallback onSubmitted;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final empty = controller.text.trim().isEmpty;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.22),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white12),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Welcome!',
              style: theme.textTheme.titleMedium?.copyWith(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              'Choose the name other players will see.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: Colors.white70,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              onChanged: onChanged,
              // The parent ignores an empty name.
              onSubmitted: (_) => onSubmitted(),
              textInputAction: TextInputAction.done,
              maxLength: 24,
              decoration: InputDecoration(
                labelText: 'Your name',
                counterText: '',
                errorText: empty ? 'Enter a name to play' : null,
                prefixIcon: const Icon(Icons.person_outline),
                suffixIcon: IconButton(
                  tooltip: 'Done',
                  onPressed: empty ? null : onSubmitted,
                  icon: const Icon(Icons.check),
                ),
                isDense: true,
                filled: true,
                fillColor: Colors.black.withValues(alpha: 0.2),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Offers the game an invite link points to.
class _InviteCard extends StatelessWidget {
  const _InviteCard({
    required this.code,
    required this.canJoin,
    required this.onJoin,
    required this.onDismiss,
  });

  final String code;
  final bool canJoin;
  final VoidCallback onJoin;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.22),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: colorScheme.secondary, width: 1.5),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.mail_outline, color: colorScheme.secondary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    "You're invited to a game",
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Dismiss invite',
                  onPressed: onDismiss,
                  icon: const Icon(Icons.close, color: Colors.white70),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Game code $code',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: Colors.white70,
                      ),
                    ),
                  ),
                  FilledButton.icon(
                    onPressed: canJoin ? onJoin : null,
                    style: FilledButton.styleFrom(
                      backgroundColor: colorScheme.secondary,
                      foregroundColor: Colors.black87,
                    ),
                    icon: const Icon(Icons.login),
                    label: const Text('Join game'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
