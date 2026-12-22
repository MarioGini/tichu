import 'package:tichu/game/game_types.dart';

/// The names of [team]'s players (0 = even seats, 1 = odd seats) in seat
/// order: "Joana and Ben".
String teamNames(List<GamePlayer> players, int team) {
  final members = [
    for (final player in players)
      if (player.seat % 2 == team) player,
  ]..sort((a, b) => a.seat.compareTo(b.seat));
  return joinNames([for (final player in members) player.name]);
}

/// "Joana", "Joana and Ben", "Joana, Ben and Lea".
String joinNames(List<String> names) => names.length < 2
    ? names.join()
    : '${names.sublist(0, names.length - 1).join(', ')} and ${names.last}';
