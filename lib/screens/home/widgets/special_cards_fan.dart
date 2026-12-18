import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// The four special cards fanned like a hand: the app's mark, next to the
/// title on home. Decoration only: hidden from screen readers.
class SpecialCardsFan extends StatelessWidget {
  const SpecialCardsFan({super.key, required this.cardHeight});

  /// The height of one card; the fan is about twice as wide.
  final double cardHeight;

  /// Left to right; the Dragon lies on top.
  static const List<String> _assets = [
    'assets/cards/special_mahjong.png',
    'assets/cards/special_dog.png',
    'assets/cards/special_phoenix.png',
    'assets/cards/special_dragon.png',
  ];

  /// Width / height of the card images (58 x 81).
  static const double _aspect = 58 / 81;

  /// The tilt of each card, in degrees, from the leftmost.
  static const _tilts = [-21.0, -7.0, 7.0, 21.0];

  @override
  Widget build(BuildContext context) {
    final cardWidth = cardHeight * _aspect;
    final step = cardWidth * 0.52;
    // Room for the outer cards' tilt and for the curve of the fan.
    final slack = cardHeight * 0.32;
    return ExcludeSemantics(
      child: SizedBox(
        width: cardWidth + step * (_assets.length - 1) + slack * 2,
        height: cardHeight + slack,
        child: Stack(
          children: [
            for (final (i, asset) in _assets.indexed)
              Positioned(
                left: slack + step * i,
                // The middle cards sit higher, like a hand held up.
                top: slack * (_tilts[i].abs() / 21) * 0.6,
                child: Transform.rotate(
                  angle: _tilts[i] * math.pi / 180,
                  alignment: Alignment.bottomCenter,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(cardHeight * 0.07),
                      boxShadow: const [
                        BoxShadow(
                          color: Colors.black38,
                          blurRadius: 4,
                          offset: Offset(1, 2),
                        ),
                      ],
                    ),
                    child: Image.asset(
                      asset,
                      width: cardWidth,
                      height: cardHeight,
                      fit: BoxFit.contain,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
