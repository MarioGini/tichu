import 'package:material_ui/material_ui.dart';

/// The letter a person's avatar shows: the first character of [name],
/// upper-cased ("Mario" → "M"), as on the profile screen.
String playerInitial(String name) {
  final trimmed = name.trim();
  return trimmed.isEmpty ? '?' : trimmed.characters.first.toUpperCase();
}
