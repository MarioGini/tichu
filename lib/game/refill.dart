/// Copies between collections that keep the memory the target already has:
/// `clear` and `addAll` would give it back and allocate it again. For the
/// playouts, which copy the same game thousands of times.
library;

/// Makes [to] a copy of [from].
void refill<T>(List<T> to, List<T> from) {
  final n = from.length;
  if (to.length > n) to.length = n;
  final kept = to.length;
  for (var i = 0; i < kept; i++) {
    to[i] = from[i];
  }
  for (var i = kept; i < n; i++) {
    to.add(from[i]);
  }
}

/// Makes [to] equal to [from].
void refillSet<T>(Set<T> to, Set<T> from) {
  if (to.isEmpty && from.isEmpty) return;
  if (to.length > from.length || !from.containsAll(to)) to.clear();
  if (to.length < from.length) to.addAll(from);
}

/// Makes [to] equal to [from].
void refillMap<K, V>(Map<K, V> to, Map<K, V> from) {
  if (to.isEmpty && from.isEmpty) return;
  for (final key in from.keys) {
    to[key] = from[key] as V;
  }
  // Longer: [to] had a key that [from] has not.
  if (to.length != from.length) _dropOthers(to, from);
}

/// Makes [to] equal to [from], with lists of its own.
void refillLists<K, T>(Map<K, List<T>> to, Map<K, List<T>> from) {
  if (to.isEmpty && from.isEmpty) return;
  for (final key in from.keys) {
    final list = to[key];
    if (list == null) {
      to[key] = List<T>.of(from[key]!);
    } else {
      refill(list, from[key]!);
    }
  }
  // Longer: [to] had a key that [from] has not.
  if (to.length != from.length) _dropOthers(to, from);
}

/// Takes the keys that [from] has not out of [to].
void _dropOthers<K, V>(Map<K, V> to, Map<K, V> from) =>
    to.removeWhere((key, _) => !from.containsKey(key));
