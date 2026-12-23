import 'package:material_ui/material_ui.dart';

/// The letter a person's avatar shows: the first character of [name],
/// upper-cased ("Mario" → "M"), as on the profile screen.
String playerInitial(String name) {
  final trimmed = name.trim();
  return trimmed.isEmpty ? '?' : trimmed.characters.first.toUpperCase();
}

/// A person's round avatar outside the table: their initial on the accent
/// colour.
class PlayerAvatar extends StatelessWidget {
  const PlayerAvatar({
    super.key,
    required this.name,
    required this.radius,
    required this.fontSize,
  });

  final String name;
  final double radius;
  final double fontSize;

  @override
  Widget build(BuildContext context) => CircleAvatar(
    radius: radius,
    backgroundColor: Theme.of(context).colorScheme.secondary,
    foregroundColor: Colors.black87,
    child: Text(
      playerInitial(name),
      style: TextStyle(fontSize: fontSize, fontWeight: FontWeight.w800),
    ),
  );
}
