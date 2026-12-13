import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:tichu/game/game_session.dart';
import 'package:tichu/game/game_types.dart';
import 'package:tichu/screens/shared/table_seats.dart';
import 'package:tichu/theme/team_colors.dart';
import 'package:tichu/widgets/player_initial.dart';

/// The four seats around a table, as in the game: the local player (or
/// seat 1 before they sit down) at the bottom, the partner opposite at the
/// top and the opponents left and right.
class LobbySeatGrid extends StatelessWidget {
  const LobbySeatGrid({
    super.key,
    required this.seats,
    required this.localPlayerId,
    required this.onClaim,
  });

  static const double _gap = 10;
  static const double _maxCardWidth = 220;
  static const double _minTableWidth = 36;
  static const double _maxTableWidth = 640;
  static const double _shortScreenHeight = 500;

  final List<GameLobbySeatSnapshot> seats;
  final String localPlayerId;

  /// Claims an open seat; `null` while busy.
  final ValueChanged<int>? onClaim;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: _maxTableWidth),
      child: LayoutBuilder(builder: _buildTable),
    ),
  );

  Widget _buildTable(BuildContext context, BoxConstraints constraints) {
    // A short (landscape phone) screen has no room for three rows: the
    // partner and the local player share the middle column instead.
    final short = MediaQuery.sizeOf(context).height < _shortScreenHeight;
    final cardWidth = short
        ? min(_maxCardWidth, (constraints.maxWidth - 2 * _gap) / 3)
        : min(
            _maxCardWidth,
            (constraints.maxWidth - 2 * _gap - _minTableWidth) / 2,
          );
    final tableWidth = constraints.maxWidth - 2 * (cardWidth + _gap);
    final localSeat = _localSeat();
    final bottomSeat = localSeat ?? 0;

    Widget card(int seatOffset) => SizedBox(
      width: cardWidth,
      child: _cardFor(
        _seatAt(bottomSeat + seatOffset),
        isOurTeam: seatOffset.isEven,
        teamLabel: switch ((localSeat, seatOffset.isEven)) {
          (null, _) => (bottomSeat + seatOffset).isEven ? 'Team 1' : 'Team 2',
          (_, true) => 'Your team',
          (_, false) => 'Other team',
        },
      ),
    );

    if (short) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          card(TableSeat.left),
          const SizedBox(width: _gap),
          Column(
            children: [
              card(TableSeat.partner),
              const SizedBox(height: _gap),
              card(0),
            ],
          ),
          const SizedBox(width: _gap),
          card(TableSeat.right),
        ],
      );
    }

    return Column(
      children: [
        card(TableSeat.partner),
        const SizedBox(height: _gap),
        Row(
          children: [
            card(TableSeat.left),
            const SizedBox(width: _gap),
            SizedBox(width: tableWidth, child: const _TableCenter()),
            const SizedBox(width: _gap),
            card(TableSeat.right),
          ],
        ),
        const SizedBox(height: _gap),
        card(0),
      ],
    );
  }

  int? _localSeat() {
    for (final seat in seats) {
      if (seat.playerId == localPlayerId) return seat.seat;
    }
    return null;
  }

  GameLobbySeatSnapshot _seatAt(int seatIndex) {
    final wrapped = seatIndex % seats.length;
    return seats.firstWhere((seat) => seat.seat == wrapped);
  }

  Widget _cardFor(
    GameLobbySeatSnapshot seat, {
    required bool isOurTeam,
    required String teamLabel,
  }) {
    final claim = onClaim;
    return LobbySeatCard(
      seat: seat,
      isOurTeam: isOurTeam,
      teamLabel: teamLabel,
      isLocalSeat: seat.playerId == localPlayerId,
      onClaim: seat.state == GameLobbySeatState.open && claim != null
          ? () => claim(seat.seat)
          : null,
    );
  }
}

/// The felt between the seats.
class _TableCenter extends StatelessWidget {
  const _TableCenter();

  @override
  Widget build(BuildContext context) => Container(
    height: LobbySeatCard.height,
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: Colors.white10),
    ),
  );
}

/// One seat of the lobby table: team, occupant and status or a
/// "Sit here" button.
class LobbySeatCard extends StatelessWidget {
  const LobbySeatCard({
    super.key,
    required this.seat,
    required this.isOurTeam,
    required this.teamLabel,
    required this.isLocalSeat,
    required this.onClaim,
  });

  /// Every card has this height, whatever its seat holds.
  static const double height = 100;

  final GameLobbySeatSnapshot seat;

  /// Same team as the seat at the bottom of the table: coloured
  /// [TeamColors.ours].
  final bool isOurTeam;
  final String teamLabel;
  final bool isLocalSeat;

  /// Claims this open seat; `null` disables the button.
  final VoidCallback? onClaim;

  @override
  Widget build(BuildContext context) {
    final isOpen = seat.state == GameLobbySeatState.open;
    final teamColor = TeamColors.of(isOurTeam: isOurTeam);

    final theme = Theme.of(context);

    return Container(
      height: height,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: isLocalSeat ? 0.32 : 0.2),
        borderRadius: BorderRadius.circular(16),
        // Same width either way so the cards never change size.
        border: Border.all(
          color: isLocalSeat ? teamColor : Colors.white12,
          width: 1.5,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: teamColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  teamLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: teamColor,
                  ),
                ),
              ),
              if (isLocalSeat)
                Text(
                  'YOU',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: teamColor,
                    fontWeight: FontWeight.w800,
                  ),
                ),
            ],
          ),
          Row(
            children: [
              if (isOpen || seat.type == PlayerType.automated)
                Icon(
                  isOpen ? Icons.event_seat_outlined : Icons.smart_toy,
                  size: 20,
                  color: Colors.white70,
                )
              else
                CircleAvatar(
                  radius: 10,
                  backgroundColor: theme.colorScheme.secondary,
                  foregroundColor: Colors.black87,
                  child: Text(
                    playerInitial(_seatPrimaryLabel(seat)),
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  _seatPrimaryLabel(seat),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium,
                ),
              ),
            ],
          ),
          SizedBox(
            height: 32,
            child: isOpen
                ? OutlinedButton(
                    onPressed: onClaim,
                    style: OutlinedButton.styleFrom(
                      padding: EdgeInsets.zero,
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: const Text('Sit here'),
                  )
                : Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      _seatStatusLabel(seat),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: Colors.white60,
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  String _seatPrimaryLabel(GameLobbySeatSnapshot seat) => switch (seat.state) {
    GameLobbySeatState.open => 'Open seat',
    GameLobbySeatState.locked => 'Locked seat',
    GameLobbySeatState.occupied => seat.displayName ?? 'Seated player',
  };

  String _seatStatusLabel(GameLobbySeatSnapshot seat) => switch (seat) {
    GameLobbySeatSnapshot(state: GameLobbySeatState.locked) => 'Unavailable',
    GameLobbySeatSnapshot(type: PlayerType.automated) => 'Bot',
    GameLobbySeatSnapshot(isConnected: true) => 'Online',
    _ => 'Offline',
  };
}
