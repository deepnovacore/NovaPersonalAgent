import 'package:flutter/services.dart';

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

  /// Scheduled run outcome; same native call as [notify].
  Future<void> notifyResult(String id, String title, String body) =>
      notify(id, title, body);

  /// Posts or replaces the system notification for task [id]. Unlike the
  /// scheduler calls this needs no ownership, and it never throws.
  static Future<void> notify(String id, String title, String body) async {
    try {
      await channel.invokeMethod<void>('notify', {
        'id': id,
        'title': title,
        'body': body,
      });
    } on MissingPluginException {
      /* Foreground-only test hosts. */
    } on PlatformException {
      /* Notifications are best effort; the task row keeps the outcome. */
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

  /// The task whose notification opened Nova, once; null otherwise.
  static Future<String?> takeOpened() async {
    try {
      return await channel.invokeMethod<String>('takeOpened');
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
