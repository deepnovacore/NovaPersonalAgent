import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../agent_core/schedule_wake.dart';
import 'schedule_reminders.dart';

/// Buttons pressed on todo reminders, kept on this device until they are
/// written to the todo: taken from native into a saved list first, each
/// cleared only once written, found stale, or refused by a newer state.
/// What each press replaced is kept too, so its undo puts back exactly that.
class ReminderActionInbox {
  ReminderActionInbox({
    this.take = ScheduleWake.takeReminderActions,
    this.key = 'reminder_actions_v1',
  });

  final Future<List<ReminderAction>> Function() take;
  final String key;

  /// Applies every waiting press. [row] reads a todo as it is now; [write]
  /// appends a life update under a stable operation id. False when life
  /// could not take writes yet, so the rest wait for the next call.
  Future<bool> drain({
    required Map? Function(String todo) row,
    required Future<void> Function(Map<String, dynamic> update, String opId)
    write,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final pending = [..._actions(prefs.getString(key)), ...await take()];
    final undos = _undos(prefs.getString('$key.undo'));
    Future<void> save() async {
      await prefs.setString(
        key,
        jsonEncode([for (final a in pending) _json(a)]),
      );
      await prefs.setString(
        '$key.undo',
        jsonEncode({
          for (final MapEntry(:key, :value) in undos.entries)
            key: {
              'status': value.status,
              'remind_at': value.remindAt,
              'wrote': value.wrote,
            },
        }),
      );
    }

    await save();
    final now = DateTime.now();
    var index = 0;
    while (index < pending.length) {
      final action = pending[index];
      final current = row(action.todo);
      // Not in this Space (or not synced here yet): it waits for the Space
      // it belongs to, for a week at most.
      if (current == null) {
        if (now.difference(action.at) > const Duration(days: 7)) {
          pending.removeAt(index);
          await save();
        } else {
          index++;
        }
        continue;
      }
      final next = reminderActionUpdate(
        action,
        current,
        undo: undos[action.todo],
      );
      if (next != null) {
        // Kept before the write: a crash after it still knows the undo.
        final before = undos[action.todo];
        if (next.undo case final undo?) {
          undos[action.todo] = undo;
        } else {
          undos.remove(action.todo);
        }
        await save();
        try {
          await write(
            next.update,
            'reminder-${action.todo}-${action.action}-'
            '${action.at.millisecondsSinceEpoch}',
          );
        } catch (error) {
          final refused =
              error is StateError && _refusals.contains(error.message);
          if (refused) {
            // The newer state wins, and nothing this press wrote is left
            // for an undo to reverse.
            undos.remove(action.todo);
          } else if (before == null) {
            undos.remove(action.todo);
          } else {
            undos[action.todo] = before;
          }
          if (!refused) {
            // Life cannot take it yet: the press waits, saved.
            await save();
            return false;
          }
        }
      }
      pending.removeAt(index);
      await save();
    }
    return true;
  }

  /// Life's answers that mean the press no longer fits the todo.
  static const _refusals = {
    'version_conflict',
    'item_not_found',
    'op_id_conflict',
    'invalid_field',
    'invalid_status',
    'invalid_remind_at',
  };

  static Map<String, Object?> _json(ReminderAction a) => {
    'todo': a.todo,
    'action': a.action,
    'at': a.at.millisecondsSinceEpoch,
    'due': a.due?.millisecondsSinceEpoch,
    'until': a.until?.millisecondsSinceEpoch,
  };

  static List<ReminderAction> _actions(String? raw) {
    try {
      final list = raw == null ? const [] : jsonDecode(raw) as List;
      DateTime? time(Object? ms) =>
          ms is int ? DateTime.fromMillisecondsSinceEpoch(ms) : null;
      return [
        for (final item in list)
          if (item case {
            'todo': final String todo,
            'action': final String action,
            'at': final int at,
          })
            (
              todo: todo,
              action: action,
              at: DateTime.fromMillisecondsSinceEpoch(at),
              due: time(item['due']),
              until: time(item['until']),
            ),
      ];
    } catch (_) {
      return [];
    }
  }

  static Map<String, ReminderUndo> _undos(String? raw) {
    try {
      final map = raw == null ? const {} : jsonDecode(raw) as Map;
      return {
        for (final MapEntry(:key, :value) in map.entries)
          if (key is String && value is Map)
            key: (
              status: value['status'] as String?,
              remindAt: value['remind_at'] as String?,
              wrote: value['wrote'] as String?,
            ),
      };
    } catch (_) {
      return {};
    }
  }
}
