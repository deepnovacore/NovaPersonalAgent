import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/services.dart';

/// One booked reminder: [tag] keys it (the tag its result notices carry).
/// [todo] is set for a todo's own reminder (`remind_at`): it rings with
/// Done and Snooze, ahead of quiet hours; null for a scheduled task's.
typedef Reminder = ({
  String tag,
  String title,
  String body,
  DateTime at,
  String? todo,
});

/// What the system lets a reminder do here: whether it may show at all
/// and whether it rings on the minute.
typedef ReminderReadiness = ({String notifications, bool exact});

/// A button pressed on a todo's reminder while NearSide may not have run:
/// `done`, `snooze` (with [until]), `undo_done` or `undo_snooze`. [due] is
/// the reminder the button belonged to, so a stale one changes nothing.
typedef ReminderAction = ({
  String todo,
  String action,
  DateTime at,
  DateTime? due,
  DateTime? until,
});

/// A reminder that could not show: `notifications_off` or
/// `missed_while_off`.
typedef UndeliveredReminder = ({
  String? todo,
  String title,
  DateTime at,
  String reason,
});

class ScheduleWake {
  /// Counts the system's background wakes of this engine's scheduler, so
  /// other work that wants the same time (the morning weather brief) can
  /// ride along.
  static final osWakes = ValueNotifier<int>(0);

  static const channel = MethodChannel('nova/schedule/v1');
  static const openedChannel = MethodChannel('nova/schedule/opened');

  static void Function()? _opened, _reminderAction;

  /// Called when a task notification is tapped while the app is on screen;
  /// null stops listening.
  static void onOpened(void Function()? listener) {
    _opened = listener;
    _listen();
  }

  /// Called when a reminder's button was pressed while NearSide runs: the
  /// action waits in [takeReminderActions].
  static void onReminderAction(void Function()? listener) {
    _reminderAction = listener;
    _listen();
  }

  static void _listen() => openedChannel.setMethodCallHandler(
    _opened == null && _reminderAction == null
        ? null
        : (call) async {
            if (call.method == 'opened') _opened?.call();
            if (call.method == 'reminderAction') _reminderAction?.call();
          },
  );
  bool available = false;
  Future<void> acquire({required bool headless}) async {
    try {
      available =
          await channel.invokeMethod<bool>('acquire', {'headless': headless}) ??
          false;
      if (!available) throw StateError('scheduler_owned_elsewhere');
    } on MissingPluginException {
      available = false;
    }
  }

  Future<void> attach(
    Future<void> Function() wake,
    void Function() expire,
  ) async {
    if (!available) return;
    channel.setMethodCallHandler((call) async {
      if (call.method == 'wake') {
        await wake();
        return {'finished': true};
      }
      if (call.method == 'expired') {
        expire();
        return true;
      }
      throw MissingPluginException();
    });
    await channel.invokeMethod<void>('ready');
  }

  Future<void> configure(bool enabled) async {
    if (available) {
      await channel.invokeMethod<void>('configure', {'enabled': enabled});
    }
  }

  /// A run parked for the foreground; [reason] is its checkpoint reason
  /// (`approval_requires_foreground` unless given), which picks the copy.
  Future<void> notifyWaiting({String? reason}) async {
    if (available) {
      await channel.invokeMethod<void>('notifyWaiting', {'reason': ?reason});
    }
  }

  /// Scheduled run outcome; same native call as [notify]. [remind] is the
  /// tag of a reminder that already showed for it, removed in its favour.
  Future<void> notifyResult(
    String id,
    String title,
    String body, {
    String? remind,
    String? message,
  }) => notify(id, title, body, remind: remind, message: message);

  /// Posts or replaces the system notification for task [id]. Unlike the
  /// scheduler calls this needs no ownership, and it never throws.
  static Future<void> notify(
    String id,
    String title,
    String body, {
    String? remind,
    String? message,
  }) async {
    try {
      await channel.invokeMethod<void>('notify', {
        'id': id,
        'title': title,
        'body': body,
        'remind': ?remind,
        'message': ?message,
      });
    } on MissingPluginException {
      /* Foreground-only test hosts. */
    } on PlatformException {
      /* Notifications are best effort; the task row keeps the outcome. */
    }
  }

  /// 15 §3.5: replaces every booked "time's up" reminder with [reminders]
  /// (local calendar notifications, at most 64 on iOS). False when the
  /// platform refused, so the caller tries again on its next change.
  /// [clear] takes back everything booked, overdue ones too (another
  /// Space); a plain empty list keeps an overdue reminder still to ring.
  static Future<bool> remind(
    List<Reminder> reminders, {
    bool clear = false,
  }) async {
    try {
      await channel.invokeMethod<void>('remind', {
        if (clear) 'clear': true,
        'reminders': [
          for (final r in reminders)
            {
              'tag': r.tag,
              'title': r.title,
              'body': r.body,
              'at': r.at.millisecondsSinceEpoch,
              'todo': ?r.todo,
            },
        ],
      });
      return true;
    } on MissingPluginException {
      return true; // Foreground-only test hosts.
    } on PlatformException {
      return false; // Without notifications the task still runs on open.
    }
  }

  /// Removes task [id]'s notification once it no longer needs the user.
  static Future<void> cancelNotice(String id) async {
    try {
      await channel.invokeMethod<void>('cancelNotice', {'id': id});
    } on MissingPluginException {
      /* Foreground-only test hosts. */
    } on PlatformException {
      /* Best effort, like posting it. */
    }
  }

  /// What the notification that opened NearSide pointed at, once: a task, a
  /// conversation and a message in it, or a todo whose reminder it was.
  /// Null when nothing opened it.
  static Future<
    ({String? task, String? conversation, String? message, String? todo})?
  >
  takeOpened() async {
    try {
      final raw = await channel.invokeMapMethod<String, dynamic>('takeOpened');
      if (raw == null) return null;
      String? text(String key) => raw[key] is String ? raw[key] : null;
      return (
        task: text('task'),
        conversation: text('conversation'),
        message: text('message'),
        todo: text('todo'),
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Null where the platform does not say (tests, desktop).
  static Future<ReminderReadiness?> reminderReadiness() async {
    try {
      final raw = await channel.invokeMapMethod<String, dynamic>(
        'reminderReadiness',
      );
      if (raw == null) return null;
      return (
        notifications: raw['notifications'] as String? ?? 'granted',
        exact: raw['exact'] != false,
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Takes back the notifications and bookings of todo reminders [tags]
  /// (the todo was closed or removed, here or on another device).
  static Future<void> dismissReminders(List<String> tags) async {
    if (tags.isEmpty) return;
    try {
      await channel.invokeMethod<void>('dismissReminders', {'tags': tags});
    } on MissingPluginException {
      /* Foreground-only test hosts. */
    } on PlatformException {
      /* Best effort: the notification stays until swiped. */
    }
  }

  static Future<void> openNotificationSettings() async {
    try {
      await channel.invokeMethod<void>('openNotificationSettings');
    } on MissingPluginException {
      /* Foreground-only test hosts. */
    } on PlatformException {
      /* Nothing to open. */
    }
  }

  static Future<List<ReminderAction>> takeReminderActions() async {
    try {
      final raw = await channel.invokeListMethod<Object?>(
        'takeReminderActions',
      );
      return [
        for (final item in raw ?? const [])
          if (item case {
            'todo': final String todo,
            'action': final String action,
            'at': final int at,
          })
            (
              todo: todo,
              action: action,
              at: DateTime.fromMillisecondsSinceEpoch(at),
              due: item['due'] is int
                  ? DateTime.fromMillisecondsSinceEpoch(item['due'] as int)
                  : null,
              until: item['until'] is int
                  ? DateTime.fromMillisecondsSinceEpoch(item['until'] as int)
                  : null,
            ),
      ];
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    }
  }

  static Future<List<UndeliveredReminder>> takeUndelivered() async {
    try {
      final raw = await channel.invokeListMethod<Object?>('takeUndelivered');
      return [
        for (final item in raw ?? const [])
          if (item case {
            'title': final String title,
            'at': final int at,
            'reason': final String reason,
          })
            (
              todo: item['todo'] as String?,
              title: title,
              at: DateTime.fromMillisecondsSinceEpoch(at),
              reason: reason,
            ),
      ];
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    }
  }

  static Future<void> requestNotifications() async {
    try {
      await channel.invokeMethod<void>('requestNotifications');
    } on MissingPluginException {
      /* Foreground-only test hosts. */
    }
  }

  Future<void> release() async {
    if (available) {
      await channel.invokeMethod<void>('release');
      channel.setMethodCallHandler(null);
      available = false;
    }
  }
}
