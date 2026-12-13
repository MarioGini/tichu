/// Names given to bots, in the order they join a table.
const botNames = ['Alice', 'Bob', 'Carol', 'Dave'];

/// The name of the [index]th bot at a table (0-based).
String botName(int index) => botNames[index % botNames.length];
