import 'dart:typed_data';

import 'package:tichu/game/game_actions.dart';
import 'package:tichu/game/turn/tichu_data.dart';

/// What the playouts of one search have in common, so that no bot is asked
/// the same question twice.
///
/// The playouts of a base state are walks through a tree of public actions.
/// A bot sees the public record and its own hand, nothing else, so at a node
/// of that tree its answer is a function of its hand: the first playout
/// that gets there asks it, the later ones read the answer.
///
/// One open-addressing table of integers holds both the tree (node, action
/// -> node) and the answers (node, hand -> action). Keys are exact, the
/// order of the cards included (the move generator's order follows the
/// hand's). There is one table per isolate, kept between searches: every
/// [root] is a node of its own, so nothing has to be cleared until the table
/// is half full.
class PlayoutTable {
  PlayoutTable._(int slots)
    : _keys = Int32List(slots * _width),
      _values = Int32List(slots);

  static final PlayoutTable instance = PlayoutTable._(1 << 15);

  /// Integers of a key: the node, up to 14 cards at six bits each, and the
  /// kind of the entry with what else belongs to it. Node 0 marks an empty
  /// slot.
  static const int _width = 5;

  Int32List _keys;
  Int32List _values;
  int _entries = 0;
  int _nodes = 0;

  /// The answers and the nodes after them, by the value of their entry.
  final List<GameAction> _answers = [];
  final List<int> _next = [];

  // The key being looked up.
  int _node = 0;
  int _a = 0;
  int _b = 0;
  int _c = 0;
  int _kind = 0;

  static const int _answer = 1;
  static const int _pass = 2;
  static const int _call = 3;
  static const int _gift = 4;
  static const int _hand = 5;
  static const int _play = 8;

  /// A new node: the state all the playouts of a search start from. Node
  /// numbers are not used again after a clear: searches may take turns on
  /// an isolate, and one whose entries are gone only has to ask again.
  int root() {
    if (_entries > _values.length >> 2) {
      _keys.fillRange(0, _keys.length, 0);
      _answers.clear();
      _next.clear();
      _entries = 0;
      if (_nodes > 1 << 30) _nodes = 0;
    }
    return ++_nodes;
  }

  /// Index of the answer at [node] of the player to act holding [hand], for
  /// [action] and [next]; -1 when nobody asked yet.
  int find(int node, List<Card> hand) {
    _setKey(node, hand, _answer);
    final slot = _find();
    return _keys[slot * _width] == 0 ? -1 : _values[slot];
  }

  GameAction action(int answer) => _answers[answer];

  /// The node after the [action] of [answer]. Kept with it, not looked up:
  /// the engine sorts the cards of an action it plays.
  int next(int answer) => _next[answer];

  /// Keeps [action] as the answer at [node] for [hand], which has none yet;
  /// returns the node [after] it.
  int add(int node, List<Card> hand, GameAction action) {
    final next = after(node, action);
    _setKey(node, hand, _answer);
    _insert(_find(), _answers.length);
    _answers.add(action);
    _next.add(next);
    return next;
  }

  /// The node after [action] at [node].
  int after(int node, GameAction action) {
    switch (action) {
      case PlayTurnAction(:final cards, :final inputWish):
        // The Phoenix's value is part of the play (halves, at most 15).
        var phoenix = 0;
        for (var i = 0; i < cards.length; i++) {
          if (cards[i].face == CardFace.phoenix) {
            phoenix = 2 + (cards[i].value * 2).round();
          }
        }
        _setKey(node, cards, _play + inputWish.index * 8 + phoenix * 256);
      case PassAction():
        _setKey(node, const [], _pass);
      case CallTichuAction():
        _setKey(node, const [], _call);
      case GiveDragonAction(:final targetPlayerId):
        _setKey(node, const [], _gift + 8 * _number(targetPlayerId));
      default:
        throw ArgumentError.value(action, 'action', 'not made in a playout');
    }
    return _child();
  }

  /// The node of a whole position: [node] with the cards of every hand.
  int position(int node, Iterable<List<Card>> hands) {
    var at = node;
    for (final hand in hands) {
      _setKey(at, hand, _hand);
      at = _child();
    }
    return at;
  }

  int _child() {
    final slot = _find();
    if (_keys[slot * _width] != 0) return _values[slot];
    final child = ++_nodes;
    _insert(slot, child);
    return child;
  }

  /// The players given a Dragon trick, in the order met.
  final List<String> _ids = [];

  int _number(String id) {
    final known = _ids.indexOf(id);
    if (known >= 0) return known;
    _ids.add(id);
    return _ids.length - 1;
  }

  void _setKey(int node, List<Card> cards, int kind) {
    _node = node;
    _kind = kind;
    var a = 0;
    var b = 0;
    var c = 0;
    for (var i = 0; i < cards.length; i++) {
      final code = _code(cards[i]);
      if (i < 5) {
        a = a << 6 | code;
      } else if (i < 10) {
        b = b << 6 | code;
      } else {
        c = c << 6 | code;
      }
    }
    _a = a;
    _b = b;
    _c = c;
  }

  /// 1 to 60, a number per card of the deck.
  static int _code(Card card) {
    final face = card.face.index;
    if (face >= CardFace.two.index && face <= CardFace.ace.index) {
      return card.color.index * 14 + face;
    }
    return face == CardFace.mahJong.index
        ? 57
        : 58 + face - CardFace.dragon.index;
  }

  /// The slot of the key, or the empty one it goes to.
  int _find() {
    final keys = _keys;
    final mask = _values.length - 1;
    // Products stay below 2^53 and bit operations within 32 bits (dart2js).
    var h = (_node * 40503 + _a * 30011 + _kind * 92821) % 4294967296;
    h ^= h ~/ 65536;
    h = (h * 48271 + _b * 69621 + _c * 16807) % 4294967296;
    h ^= h ~/ 32768;
    var slot = h & mask;
    while (true) {
      final at = slot * _width;
      final node = keys[at];
      if (node == 0 ||
          (node == _node &&
              keys[at + 1] == _a &&
              keys[at + 2] == _b &&
              keys[at + 3] == _c &&
              keys[at + 4] == _kind)) {
        return slot;
      }
      slot = (slot + 1) & mask;
    }
  }

  void _insert(int slot, int value) {
    final at = slot * _width;
    _keys[at] = _node;
    _keys[at + 1] = _a;
    _keys[at + 2] = _b;
    _keys[at + 3] = _c;
    _keys[at + 4] = _kind;
    _values[slot] = value;
    if (++_entries > _values.length >> 1) _grow();
  }

  /// Twice the slots, for a search larger than any before.
  void _grow() {
    final keys = _keys;
    final values = _values;
    _keys = Int32List(keys.length * 2);
    _values = Int32List(values.length * 2);
    for (var i = 0; i < values.length; i++) {
      final at = i * _width;
      if (keys[at] == 0) continue;
      _node = keys[at];
      _a = keys[at + 1];
      _b = keys[at + 2];
      _c = keys[at + 3];
      _kind = keys[at + 4];
      final slot = _find();
      _keys.setRange(slot * _width, (slot + 1) * _width, keys, at);
      _values[slot] = values[i];
    }
  }
}
