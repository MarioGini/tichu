/// Names given to bots, in the order they join a table.
const botNames = ['Alice', 'Bob', 'Carol', 'Dave'];

/// The name of the [index]th bot at a table (0-based).
String botName(int index) => botNames[index % botNames.length];

/// The next bot name not in [taken] (names already at the table), so a
/// bot that joins after another left never repeats a seated bot's name.
String nextBotName(Iterable<String?> taken) {
  final used = taken.toSet();
  return botNames.firstWhere(
    (name) => !used.contains(name),
    orElse: () => botName(used.length),
  );
}
