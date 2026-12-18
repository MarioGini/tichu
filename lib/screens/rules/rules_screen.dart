import 'package:material_ui/material_ui.dart';
import 'package:tichu/widgets/game_gradient_background.dart';

/// A short guide to the rules of Tichu as this app plays them.
class RulesScreen extends StatelessWidget {
  const RulesScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('How to play'),
      backgroundColor: Colors.transparent,
    ),
    extendBodyBehindAppBar: true,
    body: GameGradientBackground(
      child: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: const [
                _Section(
                  title: 'The goal',
                  icon: Icons.flag_outlined,
                  children: [
                    _Text(
                      'Two teams of two; partners sit opposite each other. '
                      'Each round, get rid of your cards early and win '
                      'tricks with points in them. The first team to reach '
                      'the target score (1000 unless the host chose '
                      'another) wins the match.',
                    ),
                  ],
                ),
                _Section(
                  title: 'A round',
                  icon: Icons.replay,
                  children: [
                    _Bullet(
                      'Everyone gets 8 cards and may call Grand Tichu, '
                      'then the other 6.',
                    ),
                    _Bullet(
                      'Everyone passes one card to each other player: '
                      'left, partner, right.',
                    ),
                    _Bullet(
                      'Whoever holds the Mah Jong leads the first trick.',
                    ),
                    _Bullet(
                      'The round ends when only one player has cards left, '
                      'or when partners go out first and second.',
                    ),
                  ],
                ),
                _Section(
                  title: 'Tricks',
                  icon: Icons.style_outlined,
                  children: [
                    _Text(
                      'The leader plays any combination. Each next player '
                      'plays a higher combination of the same kind and size, '
                      'or passes; a pass does not stop you playing later in '
                      'the trick. When the other three pass in a row, the '
                      'last player to play wins the trick and leads the next '
                      'one. Cards rank 2 (low) to Ace (high); suits do not '
                      'matter.',
                    ),
                  ],
                ),
                _Section(
                  title: 'Combinations',
                  icon: Icons.layers_outlined,
                  children: [
                    _Bullet('Single card'),
                    _Bullet('Pair'),
                    _Bullet('Three of a kind'),
                    _Bullet(
                      'Full house: three of a kind and a pair, ranked by '
                      'the three',
                    ),
                    _Bullet('Straight: 5 or more cards in a row'),
                    _Bullet(
                      'Pairs in a row: 2 or more pairs of adjacent ranks, '
                      'e.g. 3-3-4-4',
                    ),
                  ],
                ),
                _Section(
                  title: 'Bombs',
                  icon: Icons.local_fire_department_outlined,
                  children: [
                    _Text(
                      'Four of a kind, or a straight of 5 or more cards in '
                      'one suit. A bomb beats any other combination and may '
                      'be played at any time, even out of turn. A higher '
                      'bomb beats a lower one; a straight bomb beats four '
                      'of a kind, a longer one a shorter one.',
                    ),
                  ],
                ),
                _Section(
                  title: 'Special cards',
                  icon: Icons.auto_awesome_outlined,
                  children: [
                    _Special(
                      name: 'Mah Jong',
                      text:
                          'The lowest single (a 1); it can start a straight. '
                          'Whoever plays it may wish for a rank: the next '
                          'player who can play that rank in a valid '
                          'combination must, until the wish is met.',
                    ),
                    _Special(
                      name: 'Dog',
                      text:
                          'Only as a lead, on its own: it gives the lead '
                          'to your partner.',
                    ),
                    _Special(
                      name: 'Phoenix',
                      text:
                          'As a single it is half a rank above the card '
                          'before it (1½ when led), but it cannot beat the '
                          'Dragon. In a combination it stands in for any '
                          'card, but never in a bomb. Worth −25 points.',
                    ),
                    _Special(
                      name: 'Dragon',
                      text:
                          'The highest single; only a bomb beats it. Worth '
                          '25 points, but a trick won with it goes to an '
                          'opponent of your choice.',
                    ),
                  ],
                ),
                _Section(
                  title: 'Tichu calls',
                  icon: Icons.campaign_outlined,
                  children: [
                    _Bullet(
                      'Tichu: call it before you play your first card. '
                      '+100 if you go out first, −100 if not.',
                    ),
                    _Bullet(
                      'Grand Tichu: call it after seeing your first 8 '
                      'cards. +200 or −200.',
                    ),
                    _Bullet('The bonus counts for your team.'),
                  ],
                ),
                _Section(
                  title: 'Scoring',
                  icon: Icons.scoreboard_outlined,
                  children: [
                    _PointsTable(),
                    SizedBox(height: 10),
                    _Bullet(
                      'The last player still holding cards gives the tricks '
                      'they won to the player who went out first, and the '
                      'cards left in their hand to the other team.',
                    ),
                    _Bullet(
                      'Double victory: when partners go out first and '
                      'second, their team scores 200 and no cards are '
                      'counted.',
                    ),
                    _Bullet('Tichu and Grand Tichu bonuses come on top.'),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class _Section extends StatelessWidget {
  const _Section({
    required this.title,
    required this.icon,
    required this.children,
  });

  final String title;
  final IconData icon;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.22),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.white12),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, size: 20, color: theme.colorScheme.secondary),
                  const SizedBox(width: 8),
                  Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ...children,
            ],
          ),
        ),
      ),
    );
  }
}

TextStyle? _bodyStyle(BuildContext context) =>
    Theme.of(context).textTheme.bodyMedium
        ?.copyWith(color: Colors.white.withValues(alpha: 0.85));

class _Text extends StatelessWidget {
  const _Text(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(text, style: _bodyStyle(context));
}

class _Bullet extends StatelessWidget {
  const _Bullet(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('•  ', style: _bodyStyle(context)),
        Expanded(child: Text(text, style: _bodyStyle(context))),
      ],
    ),
  );
}

class _Special extends StatelessWidget {
  const _Special({required this.name, required this.text});

  final String name;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '$name  ',
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w700,
            ),
          ),
          TextSpan(text: text),
        ],
      ),
      style: _bodyStyle(context),
    ),
  );
}

/// The cards that count, and what they are worth (100 in all).
class _PointsTable extends StatelessWidget {
  const _PointsTable();

  static const _rows = [
    ('5', '5 points'),
    ('10 and King', '10 points'),
    ('Dragon', '25 points'),
    ('Phoenix', '−25 points'),
    ('All others', '0'),
  ];

  @override
  Widget build(BuildContext context) {
    final style = _bodyStyle(context);
    return Table(
      columnWidths: const {0: FlexColumnWidth(), 1: IntrinsicColumnWidth()},
      children: [
        for (final (card, points) in _rows)
          TableRow(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text(card, style: style),
              ),
              Text(
                points,
                textAlign: TextAlign.end,
                style: style?.copyWith(fontWeight: FontWeight.w700),
              ),
            ],
          ),
      ],
    );
  }
}
