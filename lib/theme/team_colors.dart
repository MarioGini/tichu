import 'package:material_ui/material_ui.dart';

/// The two team colours, used everywhere a team is shown: the local
/// player's team is always [ours], the other team always [theirs].
abstract final class TeamColors {
  static const Color ours = Color(0xFF67D99A);
  static const Color theirs = Color(0xFFFFB74D);

  static Color of({required bool isOurTeam}) => isOurTeam ? ours : theirs;
}
