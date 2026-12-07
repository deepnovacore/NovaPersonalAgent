import 'package:flutter/services.dart';

/// One booked reminder: [tag] keys it (the tag its result notices carry).
typedef Reminder = ({String tag, String title, String body, DateTime at});

class ScheduleWake {
  static const channel = MethodChannel('nova/schedule/v1');
  static const openedChannel = MethodChannel('nova/schedule/opened');

  /// Called when a task notification is tapped while the app is on screen;
  /// null stops listening.
  static void onOpened(void Function()? listener) =>
      openedChannel.setMethodCallHandler(
        listener == null
            ? null
            : (call) async {
                if (call.method == 'opened') listener();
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

  Future<void> notifyWaiting() async {
    if (available) await channel.invokeMethod<void>('notifyWaiting');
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
  static Future<bool> remind(List<Reminder> reminders) async {
    try {
      await channel.invokeMethod<void>('remind', {
        'reminders': [
          for (final r in reminders)
            {
              'tag': r.tag,
              'title': r.title,
              'body': r.body,
              'at': r.at.millisecondsSinceEpoch,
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

  /// What the notification that opened Nova pointed at, once: a task, or a
  /// conversation and a message in it. Null when nothing opened it.
  static Future<({String? task, String? conversation, String? message})?>
  takeOpened() async {
    try {
      final raw = await channel.invokeMapMethod<String, dynamic>('takeOpened');
      if (raw == null) return null;
      String? text(String key) => raw[key] is String ? raw[key] : null;
      return (
        task: text('task'),
        conversation: text('conversation'),
        message: text('message'),
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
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
