import 'package:material_ui/material_ui.dart';

/// Round badge with an icon and a label that slams in from above.
class EventSlamOverlay extends StatelessWidget {
  const EventSlamOverlay({
    super.key,
    required this.slide,
    required this.scale,
    required this.icon,
    required this.label,
    this.gradientColors,
  });

  final Animation<Offset> slide;
  final Animation<double> scale;
  final IconData icon;
  final String label;
  final List<Color>? gradientColors;

  @override
  Widget build(BuildContext context) => SlideTransition(
    position: slide,
    child: ScaleTransition(
      scale: scale,
      child: Container(
        width: 140,
        height: 140,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(
            colors:
                gradientColors ??
                [
                  Colors.orangeAccent,
                  Colors.deepOrange.shade700,
                  Colors.black87,
                ],
            stops: const [0.0, 0.6, 1.0],
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.6),
              blurRadius: 20,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: Colors.white, size: 42),
              Text(
                label,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 2,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
