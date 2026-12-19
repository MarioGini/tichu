import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' hide Card;

import 'package:tichu/theme/team_colors.dart';
import 'package:tichu/widgets/player_initial.dart';
import 'package:tichu/widgets/player_state_frame.dart';

class OpponentDisplay extends StatelessWidget {
  const OpponentDisplay({
    super.key,
    required this.name,
    required this.cardCount,
    required this.isActive,
    required this.isFinished,
    required this.tichuDeclared,
    required this.grandTichuDeclared,
    required this.finishPosition,
    required this.isBot,
    required this.isOurTeam,
    required this.teamScore,
    this.showPoints = true,
    this.pill = false,
    this.avatarName,
  });

  final String name;
  final int cardCount;
  final bool isActive;
  final bool isFinished;
  final bool tichuDeclared;
  final bool grandTichuDeclared;
  final int? finishPosition;

  /// Bots all share the robot avatar; people show their initial, as on
  /// their profile.
  final bool isBot;

  /// The name whose initial a person's avatar shows; defaults to [name]
  /// (the local player's tile is labelled "You").
  final String? avatarName;

  /// Tints the avatar in the team's colour ([TeamColors]).
  final bool isOurTeam;
  final int teamScore;
  final bool showPoints;

  static const double _maxNameWidth = 80;

  /// Width of a square tile's content, the same for every seat, so a badge
  /// never makes one tile's avatar and name smaller than the others'.
  static const double _tileContentWidth = 96;

  /// Draw a wide, low seat pill that fills the given box (phone landscape)
  /// instead of a square tile.
  final bool pill;

  @override
  Widget build(BuildContext context) {
    if (pill) return _buildPill(context);
    final colorScheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) => Center(
        child: SizedBox.square(
          dimension: math.max<double>(
            0,
            math.min(constraints.maxWidth, constraints.maxHeight),
          ),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            margin: const EdgeInsets.all(6),
            padding: const EdgeInsets.all(8),
            decoration: _boxDecoration(colorScheme),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: _tileContent(context, colorScheme),
            ),
          ),
        ),
      ),
    );
  }

  /// Wide seat pill: avatar with card count, name and points, badges.
  Widget _buildPill(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: _boxDecoration(colorScheme)
          .copyWith(borderRadius: BorderRadius.circular(999)),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _avatar(size: 34),
            const SizedBox(width: 8),
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  style: Theme.of(context).textTheme.titleSmall
                      ?.copyWith(color: Colors.white, height: 1.1),
                ),
                // A finished seat keeps its points next to its place.
                Text.rich(
                  TextSpan(
                    children: [
                      if (finishPosition != null)
                        TextSpan(
                          text: finishPlaceLabel(finishPosition!),
                          style: const TextStyle(color: Colors.greenAccent),
                        ),
                      if (finishPosition != null && showPoints)
                        const TextSpan(text: ' · '),
                      if (showPoints)
                        TextSpan(text: '$teamScore pts')
                      else if (finishPosition == null)
                        TextSpan(text: '$cardCount cards'),
                    ],
                  ),
                  style: Theme.of(context).textTheme.labelSmall
                      ?.copyWith(color: Colors.white60),
                ),
              ],
            ),
            if (tichuDeclared || grandTichuDeclared) ...[
              const SizedBox(width: 6),
              _tichuBadge(context, isHorizontal: true, compact: true),
            ],
            const SizedBox(width: 6),
          ],
        ),
      ),
    );
  }

  // ───── shared building blocks ─────

  Widget _tileContent(BuildContext context, ColorScheme colorScheme) =>
      SizedBox(
        width: _tileContentWidth,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _avatar(size: 34),
            const SizedBox(height: 2),
            // A long name is cut off rather than shrinking the whole tile.
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: _maxNameWidth),
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleSmall
                    ?.copyWith(color: Colors.white),
              ),
            ),
            // Points and Tichu badge share one row; the finish position sits on
            // the avatar badge, so finished tiles stay as compact as live ones.
            if (showPoints || tichuDeclared || grandTichuDeclared)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (showPoints)
                        Text(
                          '$teamScore pts',
                          style: Theme.of(context).textTheme.labelSmall
                              ?.copyWith(color: Colors.white60),
                        ),
                      if (showPoints && (tichuDeclared || grandTichuDeclared))
                        const SizedBox(width: 6),
                      _tichuBadge(context, isHorizontal: true, compact: true),
                    ],
                  ),
                ),
              ),
            if (isFinished && finishPosition == null)
              _statusPill(context, colorScheme),
          ],
        ),
      );

  /// Round avatar (robot or initial) with a corner badge: a small card
  /// with the number of cards left, or once out a medal with the place.
  Widget _avatar({required double size}) {
    final ringColor = isFinished
        ? Colors.greenAccent
        : isActive
        ? Colors.amber
        : Colors.white24;
    final teamColor = TeamColors.of(isOurTeam: isOurTeam);
    final badge = _cornerBadge();
    return SizedBox(
      width: size + 12,
      height: size + 6,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: 0,
            top: 0,
            child: Container(
              width: size,
              height: size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  colors: [
                    teamColor.withValues(alpha: 0.38),
                    teamColor.withValues(alpha: 0.16),
                  ],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                border: Border.all(color: ringColor, width: isActive ? 2 : 1),
              ),
              alignment: Alignment.center,
              child: isBot
                  ? Icon(Icons.smart_toy, size: size * 0.6, color: teamColor)
                  : Text(
                      playerInitial(avatarName ?? name),
                      style: TextStyle(
                        color: teamColor,
                        fontSize: size * 0.5,
                        fontWeight: FontWeight.w800,
                        height: 1,
                      ),
                    ),
            ),
          ),
          if (badge != null) Positioned(right: 0, bottom: 0, child: badge),
        ],
      ),
    );
  }

  static const _badgeText = TextStyle(
    color: Color(0xFF0B3B2A),
    fontSize: 11,
    fontWeight: FontWeight.w800,
    height: 1,
  );

  /// The place medal once out, else a card with the cards left; nothing
  /// for an empty hand that has no place (yet).
  Widget? _cornerBadge() {
    final place = finishPosition;
    if (place != null) {
      return Container(
        key: const ValueKey('finish-medal'),
        width: 20,
        height: 20,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: finishPlaceColor(place),
          shape: BoxShape.circle,
          border: Border.all(color: const Color(0xFF0B3B2A), width: 1.5),
          boxShadow: const [BoxShadow(color: Colors.black38, blurRadius: 3)],
        ),
        child: Text('$place', style: _badgeText),
      );
    }
    if (cardCount == 0) return null;
    return CardCountBadge(key: const ValueKey('card-count'), count: cardCount);
  }

  BoxDecoration _boxDecoration(ColorScheme colorScheme) =>
      buildPlayerStateFrameDecoration(
        isActive: isActive,
        isFinished: isFinished,
        borderRadius: 12,
      );

  Widget _statusPill(BuildContext context, ColorScheme colorScheme) {
    if (!isFinished) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.greenAccent.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.greenAccent),
      ),
      child: Text(
        'Out',
        style: Theme.of(context).textTheme.labelSmall
            ?.copyWith(color: Colors.greenAccent),
      ),
    );
  }

  Widget _tichuBadge(
    BuildContext context, {
    required bool isHorizontal,
    bool compact = false,
  }) {
    if (!tichuDeclared && !grandTichuDeclared) return const SizedBox.shrink();

    final badgeColor = grandTichuDeclared ? Colors.deepOrange : Colors.orange;
    final label = grandTichuDeclared ? 'GRAND' : 'TICHU';

    return Padding(
      padding: EdgeInsets.only(
        left: isHorizontal && !compact ? 8 : 0,
        top: isHorizontal ? 0 : 6,
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: badgeColor,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          label,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: Colors.white,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.2,
          ),
        ),
      ),
    );
  }
}

/// A small upright card showing [count], so the number reads as "cards
/// left". Used on the seat tiles and in the local player's hand header.
class CardCountBadge extends StatelessWidget {
  const CardCountBadge({super.key, required this.count});

  final int count;

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minWidth: 16),
    height: 21,
    padding: const EdgeInsets.symmetric(horizontal: 3),
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(4),
      border: Border.all(color: const Color(0xFF0B3B2A), width: 1.5),
      boxShadow: const [BoxShadow(color: Colors.black38, blurRadius: 3)],
    ),
    child: Text('$count', style: OpponentDisplay._badgeText),
  );
}
