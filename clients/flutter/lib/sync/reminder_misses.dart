import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../agent_core/schedule_wake.dart';

/// Why a todo's reminder did not show here: `notifications_off` or
/// `missed_while_off`, and when it was due.
typedef ReminderMiss = ({String reason, DateTime at});

/// Reminders this device could not show, by todo, kept until the todo is
/// closed, gets a new time, or (for `notifications_off`) notifications come
/// back. The rows of 朝暮 and the item list mark them; nothing pops up.
class ReminderMisses extends ChangeNotifier {
  ReminderMisses({this.key = 'reminder_misses_v1'});
  static final shared = ReminderMisses();
  final String key;
  final _byTodo = <String, ReminderMiss>{};
  bool _loaded = false;

  /// The miss for [row]'s reminder as it is now; null once the todo moved
  /// on (closed, or another time) or nothing was missed.
  ReminderMiss? of(Map row) {
    final id = row['id'], miss = id is String ? _byTodo[id] : null;
    if (miss == null) return null;
    final at = DateTime.tryParse(row['remind_at'] as String? ?? '');
    return at != null && at.difference(miss.at).inMilliseconds.abs() < 1000
        ? miss
        : null;
  }

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = (await SharedPreferences.getInstance()).getString(key);
      final map = raw == null ? null : jsonDecode(raw);
      if (map is Map) {
        for (final MapEntry(:key, :value) in map.entries) {
          if (key is! String) continue;
          if (value case {'reason': final String reason, 'at': final int at}) {
            _byTodo[key] = (
              reason: reason,
              at: DateTime.fromMillisecondsSinceEpoch(at),
            );
          }
        }
      }
    } catch (_) {
      // A corrupt record only loses the marks.
    }
    notifyListeners();
  }

  void add(List<UndeliveredReminder> misses) {
    var changed = false;
    for (final miss in misses) {
      final todo = miss.todo;
      if (todo == null) continue;
      _byTodo[todo] = (reason: miss.reason, at: miss.at);
      changed = true;
    }
    if (changed) _changed();
  }

  /// Drops marks that no longer hold against [todos] (closed, or set to
  /// another time) and, when [notificationsOn], the ones notifications
  /// being off explained. A todo not in [todos] may be another Space's: its
  /// mark stays (never shown here) until the oldest are trimmed.
  void prune(List<Object?> todos, {bool notificationsOn = false}) {
    final rows = {
      for (final row in todos)
        if (row is Map && row['id'] is String) row['id'] as String: row,
    };
    final before = _byTodo.length;
    _byTodo.removeWhere((id, miss) {
      final row = rows[id];
      if (row == null) return false;
      if (!const ['open', 'doing', 'waiting'].contains(row['status'])) {
        return true;
      }
      final at = DateTime.tryParse(row['remind_at'] as String? ?? '');
      if (at == null || at.difference(miss.at).inMilliseconds.abs() >= 1000) {
        return true;
      }
      return notificationsOn && miss.reason == 'notifications_off';
    });
    // Bounded: the oldest marks go first.
    if (_byTodo.length > 200) {
      final oldest = _byTodo.entries.toList()
        ..sort((a, b) => a.value.at.compareTo(b.value.at));
      for (final entry in oldest.take(_byTodo.length - 200)) {
        _byTodo.remove(entry.key);
      }
    }
    if (_byTodo.length != before) _changed();
  }

  void _changed() {
    notifyListeners();
    final encoded = jsonEncode({
      for (final MapEntry(:key, :value) in _byTodo.entries)
        key: {'reason': value.reason, 'at': value.at.millisecondsSinceEpoch},
    });
    SharedPreferences.getInstance()
        .then((prefs) => prefs.setString(key, encoded))
        .ignore();
  }
}
