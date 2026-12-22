import 'package:material_ui/material_ui.dart';

/// The table's felt, behind the game and the screens around it.
class GameGradientBackground extends StatelessWidget {
  const GameGradientBackground({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    // Card-table felt: lighter in the middle, darker towards the edges.
    final surface = Theme.of(context).colorScheme.surface;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: surface,
        gradient: RadialGradient(
          radius: 1.1,
          colors: [
            Color.lerp(surface, const Color(0xFF2E8B57), 0.35)!,
            surface,
            Color.lerp(surface, Colors.black, 0.35)!,
          ],
          stops: const [0, 0.6, 1],
        ),
      ),
      child: child,
    );
  }
}

/// Brighter felt behind home and the lobby.
class LobbyGradientBackground extends StatelessWidget {
  const LobbyGradientBackground({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(
      gradient: RadialGradient(
        center: Alignment(0, -0.4),
        radius: 1.3,
        colors: [Color(0xFF1C7A50), Color(0xFF0F5D3D), Color(0xFF07301F)],
        stops: [0, 0.55, 1],
      ),
    ),
    child: child,
  );
}
