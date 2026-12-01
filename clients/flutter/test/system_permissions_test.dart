import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/permissions/system_permissions.dart';

class _ReplyAgent implements LocalAgent {
  _ReplyAgent(this.reply);
  final Map<String, Object?> reply;
  final calls = <(String, Map<String, dynamic>)>[];
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> input = const {},
  ]) async {
    calls.add((method, input));
    return Map.of(reply);
  }
}

/// Answers [reply]; requests or status reads can be made to throw like a
/// failing platform channel.
class _FlakyAgent implements LocalAgent {
  _FlakyAgent(this.reply);
  final Map<String, Object?> reply;
  final calls = <String>[];
  PlatformException? failRequests;
  bool failStatus = false;
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> input = const {},
  ]) async {
    calls.add(method);
    if (method == 'requestPermission' && failRequests != null) {
      throw failRequests!;
    }
    if (method == 'permissionStatus' && failStatus) {
      throw PlatformException(code: 'native_operation_failed');
    }
    return Map.of(reply);
  }
}

/// Each request waits on a completer, so a test controls when the "dialog"
/// is answered. Answering sets every part of the requested row.
class _ManualBackend implements PermissionBackend {
  final Map<PermissionPart, PermissionStatus> current = {};
  final calls = <SystemPermission>[];
  final dialogs = <Completer<PermissionStatus>>[];
  @override
  Future<Map<PermissionPart, PermissionStatus>> statuses() async =>
      Map.of(current);
  @override
  Future<Map<PermissionPart, PermissionStatus>> request(
    SystemPermission permission,
  ) async {
    calls.add(permission);
    final dialog = Completer<PermissionStatus>();
    dialogs.add(dialog);
    final answer = await dialog.future;
    for (final part in permission.parts) {
      if (current[part] != PermissionStatus.denied) current[part] = answer;
    }
    return Map.of(current);
  }
}

void main() {
  test('concurrent requests for one permission share one prompt', () async {
    final backend = _ManualBackend();
    final permissions = PermissionCoordinator(
      backend: backend,
      isForeground: () => true,
    );
    final first = permissions.request(SystemPermission.calendar);
    final second = permissions.request(SystemPermission.calendar);
    await pumpEventQueue();
    expect(backend.calls, [SystemPermission.calendar]);
    backend.dialogs.single.complete(PermissionStatus.granted);
    expect(await first, PermissionStatus.granted);
    expect(await second, PermissionStatus.granted);
    expect(
      permissions.status(SystemPermission.calendar),
      PermissionStatus.granted,
    );
    // Answered: later asks do not reach the OS.
    expect(
      await permissions.request(SystemPermission.calendar),
      PermissionStatus.granted,
    );
    expect(backend.calls, hasLength(1));
  });

  test('different permissions wait their turn, in order', () async {
    final backend = _ManualBackend();
    final permissions = PermissionCoordinator(
      backend: backend,
      isForeground: () => true,
    );
    final calendar = permissions.request(SystemPermission.calendar);
    final notifications = permissions.request(SystemPermission.notifications);
    await pumpEventQueue();
    // Only one dialog is up.
    expect(backend.calls, [SystemPermission.calendar]);
    backend.dialogs[0].complete(PermissionStatus.denied);
    expect(await calendar, PermissionStatus.denied);
    await pumpEventQueue();
    expect(backend.calls, [
      SystemPermission.calendar,
      SystemPermission.notifications,
    ]);
    backend.dialogs[1].complete(PermissionStatus.granted);
    expect(await notifications, PermissionStatus.granted);
  });

  test('a failed prompt does not block the next one', () async {
    final backend = _ManualBackend();
    final permissions = PermissionCoordinator(
      backend: backend,
      isForeground: () => true,
    );
    final failed = permissions.request(SystemPermission.calendar);
    final next = permissions.request(SystemPermission.notifications);
    await pumpEventQueue();
    backend.dialogs[0].completeError(StateError('channel'));
    await expectLater(failed, throwsStateError);
    await pumpEventQueue();
    backend.dialogs[1].complete(PermissionStatus.granted);
    expect(await next, PermissionStatus.granted);
  });

  test('in the background nothing is asked; the status is returned', () async {
    final backend = _ManualBackend()
      ..current[PermissionPart.notifications] = PermissionStatus.notDetermined;
    var foreground = false;
    final permissions = PermissionCoordinator(
      backend: backend,
      isForeground: () => foreground,
    );
    await permissions.refresh();
    expect(
      await permissions.request(SystemPermission.notifications),
      PermissionStatus.notDetermined,
    );
    expect(backend.calls, isEmpty);
    foreground = true;
    final asked = permissions.request(SystemPermission.notifications);
    await pumpEventQueue();
    expect(backend.calls, [SystemPermission.notifications]);
    backend.dialogs.single.complete(PermissionStatus.granted);
    expect(await asked, PermissionStatus.granted);
  });

  test('a queued request is dropped if the app leaves the foreground while '
      'it waits', () async {
    final backend = _ManualBackend()
      ..current.addAll({
        PermissionPart.calendar: PermissionStatus.notDetermined,
        PermissionPart.reminders: PermissionStatus.notDetermined,
        PermissionPart.notifications: PermissionStatus.notDetermined,
      });
    var foreground = true;
    final permissions = PermissionCoordinator(
      backend: backend,
      isForeground: () => foreground,
    );
    await permissions.refresh();
    final calendar = permissions.request(SystemPermission.calendar);
    // Admitted while on screen, but queued behind the calendar dialog.
    final notifications = permissions.request(SystemPermission.notifications);
    await pumpEventQueue();
    expect(backend.calls, [SystemPermission.calendar]);
    foreground = false;
    backend.dialogs.single.complete(PermissionStatus.granted);
    expect(await calendar, PermissionStatus.granted);
    expect(
      await notifications,
      PermissionStatus.notDetermined,
      reason: 'the second dialog must not reach the OS off screen',
    );
    expect(backend.calls, [SystemPermission.calendar]);

    // Back on screen, it can be asked again.
    foreground = true;
    final again = permissions.request(SystemPermission.notifications);
    await pumpEventQueue();
    expect(backend.calls.last, SystemPermission.notifications);
    backend.dialogs.last.complete(PermissionStatus.granted);
    expect(await again, PermissionStatus.granted);
  });

  testWidgets('a queued request survives the inactive moment after a dialog '
      'but not leaving the screen', (tester) async {
    final binding = tester.binding;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final backend = _ManualBackend()
      ..current.addAll({
        PermissionPart.calendar: PermissionStatus.notDetermined,
        PermissionPart.reminders: PermissionStatus.notDetermined,
        PermissionPart.notifications: PermissionStatus.notDetermined,
      });
    // The real lifecycle checks, as on a phone.
    final permissions = PermissionCoordinator(backend: backend);
    await tester.runAsync(permissions.refresh);
    late PermissionStatus calendar, notifications;
    unawaited(
      permissions
          .request(SystemPermission.calendar)
          .then((value) => calendar = value),
    );
    unawaited(
      permissions
          .request(SystemPermission.notifications)
          .then((value) => notifications = value),
    );
    await tester.pump();
    expect(backend.calls, [SystemPermission.calendar]);
    // The first dialog is answered while iOS still reports inactive.
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    backend.dialogs.single.complete(PermissionStatus.granted);
    await tester.pump();
    expect(calendar, PermissionStatus.granted);
    expect(backend.calls, [
      SystemPermission.calendar,
      SystemPermission.notifications,
    ], reason: 'inactive is not off screen');
    backend.dialogs.last.complete(PermissionStatus.granted);
    await tester.pump();
    expect(notifications, PermissionStatus.granted);

    permissions.dispose();

    // Really leaving (hidden, then paused) still drops a queued one.
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final later = _ManualBackend()
      ..current.addAll({
        PermissionPart.calendar: PermissionStatus.notDetermined,
        PermissionPart.reminders: PermissionStatus.notDetermined,
        PermissionPart.notifications: PermissionStatus.notDetermined,
      });
    final leaving = PermissionCoordinator(backend: later);
    await tester.runAsync(leaving.refresh);
    unawaited(leaving.request(SystemPermission.notifications));
    unawaited(
      leaving
          .request(SystemPermission.calendar)
          .then((value) => calendar = value),
    );
    await tester.pump();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    later.dialogs.single.complete(PermissionStatus.granted);
    await tester.pump();
    expect(later.calls, [SystemPermission.notifications]);
    expect(calendar, PermissionStatus.notDetermined);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    leaving.dispose();
  });

  test(
    'a queued request is dropped once the coordinator is disposed',
    () async {
      final backend = _ManualBackend();
      final permissions = PermissionCoordinator(
        backend: backend,
        isForeground: () => true,
      );
      final calendar = permissions.request(SystemPermission.calendar);
      final notifications = permissions.request(SystemPermission.notifications);
      await pumpEventQueue();
      permissions.dispose();
      backend.dialogs.single.complete(PermissionStatus.granted);
      await calendar;
      await notifications;
      expect(backend.calls, [SystemPermission.calendar]);
    },
  );

  test(
    'Calendar asks for calendar only; reminders do not matter to the row',
    () async {
      final backend = _ManualBackend()
        ..current.addAll({
          PermissionPart.calendar: PermissionStatus.notDetermined,
          PermissionPart.reminders: PermissionStatus.notDetermined,
        });
      final permissions = PermissionCoordinator(
        backend: backend,
        isForeground: () => true,
      );
      await permissions.refresh();
      expect(SystemPermission.calendar.parts, [PermissionPart.calendar]);
      final asked = permissions.request(SystemPermission.calendar);
      await pumpEventQueue();
      expect(backend.calls, [SystemPermission.calendar]);
      backend.dialogs.single.complete(PermissionStatus.granted);
      // The row is on though reminders was never asked.
      expect(await asked, PermissionStatus.granted);
      expect(
        permissions.part(PermissionPart.reminders),
        PermissionStatus.notDetermined,
      );
      // And a reminders decision either way does not move the row.
      backend.current[PermissionPart.reminders] = PermissionStatus.denied;
      await permissions.refresh();
      expect(
        permissions.status(SystemPermission.calendar),
        PermissionStatus.granted,
      );
    },
  );

  test('a row follows its parts, most actionable first', () async {
    Future<PermissionStatus> row(PermissionStatus status) async {
      final backend = _ManualBackend()
        ..current[PermissionPart.calendar] = status;
      final permissions = PermissionCoordinator(
        backend: backend,
        isForeground: () => true,
      );
      await permissions.refresh();
      return permissions.status(SystemPermission.calendar);
    }

    for (final status in PermissionStatus.values) {
      if (status == PermissionStatus.unavailable) continue;
      expect(await row(status), status);
    }
    // Restricted cannot be asked for.
    final backend = _ManualBackend()
      ..current[PermissionPart.notifications] = PermissionStatus.restricted;
    final permissions = PermissionCoordinator(
      backend: backend,
      isForeground: () => true,
    );
    await permissions.refresh();
    expect(
      await permissions.request(SystemPermission.notifications),
      PermissionStatus.restricted,
    );
    expect(backend.calls, isEmpty);
    expect(
      permissions.status(SystemPermission.calendar),
      PermissionStatus.unavailable,
    );
  });

  test('add-only calendar access is limited, not denied, and is not asked '
      'again', () async {
    final backend = _ManualBackend()
      ..current[PermissionPart.calendar] = PermissionStatus.writeOnly;
    final permissions = PermissionCoordinator(
      backend: backend,
      isForeground: () => true,
    );
    await permissions.refresh();
    expect(
      permissions.status(SystemPermission.calendar),
      PermissionStatus.writeOnly,
    );
    expect(
      await permissions.request(SystemPermission.calendar),
      PermissionStatus.writeOnly,
    );
    expect(backend.calls, isEmpty, reason: 'only Settings can raise it');

    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final native = NativePermissionBackend(
      _ReplyAgent({'calendar': 'write_only', 'reminders': 'denied'}),
    );
    expect(await native.statuses(), {
      PermissionPart.calendar: PermissionStatus.writeOnly,
      PermissionPart.reminders: PermissionStatus.denied,
    });
  });

  test(
    'a failed request is logged, re-reads the OS and stays retryable',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final logs = <String>[];
      final original = debugPrint;
      debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
      addTearDown(() => debugPrint = original);

      final agent = _FlakyAgent({'calendar': 'not_determined'})
        ..failRequests = PlatformException(code: 'foreground_required');
      final permissions = PermissionCoordinator(
        backend: NativePermissionBackend(agent),
        isForeground: () => true,
      );
      await permissions.refresh();
      var changes = 0;
      permissions.addListener(() => changes++);

      expect(
        await permissions.request(SystemPermission.calendar),
        PermissionStatus.notDetermined,
      );
      expect(
        logs.where(
          (l) =>
              l.startsWith('[NovaPermission]') &&
              l.contains('foreground_required'),
        ),
        isNotEmpty,
        reason: 'a failure must leave a trace',
      );
      expect(permissions.failed(SystemPermission.calendar), isTrue);
      expect(changes, greaterThan(0), reason: 'the row is told');

      // Retry reaches the OS again and succeeds.
      agent
        ..failRequests = null
        ..reply['calendar'] = 'granted';
      expect(
        await permissions.request(SystemPermission.calendar),
        PermissionStatus.granted,
      );
      expect(agent.calls.where((c) => c == 'requestPermission'), hasLength(2));
      expect(permissions.failed(SystemPermission.calendar), isFalse);
    },
  );

  test('a failed status read keeps what was known', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final agent = _FlakyAgent({'calendar': 'granted'});
    final permissions = PermissionCoordinator(
      backend: NativePermissionBackend(agent),
      isForeground: () => true,
    );
    await permissions.refresh();
    agent.failStatus = true;
    await permissions.refresh();
    expect(
      permissions.status(SystemPermission.calendar),
      PermissionStatus.granted,
    );
  });

  test('the iOS backend reads calendar and reminders separately', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final agent = _ReplyAgent({
      'calendar': 'denied',
      'reminders': 'not_determined',
      'notifications': 'restricted',
    });
    final backend = NativePermissionBackend(agent);
    expect(await backend.statuses(), {
      PermissionPart.calendar: PermissionStatus.denied,
      PermissionPart.reminders: PermissionStatus.notDetermined,
      PermissionPart.notifications: PermissionStatus.restricted,
    });
    agent.reply['reminders'] = 'granted';
    expect(
      (await backend.request(
        SystemPermission.calendar,
      ))[PermissionPart.reminders],
      PermissionStatus.granted,
    );
    expect(agent.calls.last.$1, 'requestPermission');
    expect(agent.calls.last.$2, {'permission': 'calendar'});
    expect(agent.calls.where((c) => c.$1 == 'requestPermission'), hasLength(1));
  });

  test('refresh notifies only when a status changed', () async {
    final backend = _ManualBackend()
      ..current[PermissionPart.calendar] = PermissionStatus.notDetermined;
    final permissions = PermissionCoordinator(
      backend: backend,
      isForeground: () => true,
    );
    var changes = 0;
    permissions.addListener(() => changes++);
    await permissions.refresh();
    await permissions.refresh();
    expect(changes, 1);
    backend.current[PermissionPart.calendar] = PermissionStatus.granted;
    await permissions.refresh();
    expect(changes, 2);
    expect(
      permissions.status(SystemPermission.calendar),
      PermissionStatus.granted,
    );
  });

  test('a request that never answers releases the queue after a while', () {
    fakeAsync((async) {
      final backend = _ManualBackend()
        ..current.addAll({
          PermissionPart.calendar: PermissionStatus.notDetermined,
          PermissionPart.reminders: PermissionStatus.notDetermined,
          PermissionPart.notifications: PermissionStatus.notDetermined,
        });
      final permissions = PermissionCoordinator(
        backend: backend,
        isForeground: () => true,
      );
      permissions.refresh();
      async.flushMicrotasks();
      PermissionStatus? calendar, notifications;
      permissions.request(SystemPermission.calendar).then((s) => calendar = s);
      permissions
          .request(SystemPermission.notifications)
          .then((s) => notifications = s);
      async.flushMicrotasks();
      // The calendar call never completes; a dialog may stay up a while.
      async.elapse(const Duration(seconds: 119));
      expect(calendar, isNull);
      expect(backend.calls, [SystemPermission.calendar]);
      async.elapse(const Duration(seconds: 2));
      expect(calendar, PermissionStatus.notDetermined);
      expect(backend.calls, [
        SystemPermission.calendar,
        SystemPermission.notifications,
      ]);
      backend.dialogs.last.complete(PermissionStatus.granted);
      async.flushMicrotasks();
      expect(notifications, PermissionStatus.granted);
    });
  });

  test('a request and the status read after it both hanging still shows the '
      'retry hint and frees the queue', () {
    fakeAsync((async) {
      final backend = _HangingBackend()
        ..current.addAll({
          PermissionPart.calendar: PermissionStatus.notDetermined,
          PermissionPart.notifications: PermissionStatus.notDetermined,
        });
      final permissions = PermissionCoordinator(
        backend: backend,
        isForeground: () => true,
      );
      permissions.refresh();
      async.flushMicrotasks();
      backend.hang = true;
      var changes = 0;
      permissions.addListener(() => changes++);
      PermissionStatus? calendar;
      permissions.request(SystemPermission.calendar).then((s) => calendar = s);
      async.flushMicrotasks();
      async.elapse(const Duration(minutes: 2, seconds: 1));
      // The hint is out before the status read gives up.
      expect(permissions.failed(SystemPermission.calendar), isTrue);
      expect(changes, greaterThan(0));
      async.elapse(const Duration(seconds: 6));
      expect(calendar, PermissionStatus.notDetermined);
      // Later requests are not stuck behind it.
      backend.hang = false;
      PermissionStatus? notifications;
      permissions
          .request(SystemPermission.notifications)
          .then((s) => notifications = s);
      async.flushMicrotasks();
      backend.dialogs.last.complete(PermissionStatus.granted);
      async.flushMicrotasks();
      expect(notifications, PermissionStatus.granted);
    });
  });

  test(
    'a tap dropped because the app left the screen leaves the retry hint',
    () async {
      final backend = _ManualBackend()
        ..current.addAll({
          PermissionPart.calendar: PermissionStatus.notDetermined,
          PermissionPart.notifications: PermissionStatus.notDetermined,
        });
      var onScreen = true;
      final permissions = PermissionCoordinator(
        backend: backend,
        isForeground: () => true,
        stillOnScreen: () => onScreen,
      );
      await permissions.refresh();
      final first = permissions.request(SystemPermission.notifications);
      final queued = permissions.request(SystemPermission.calendar);
      await pumpEventQueue();
      onScreen = false;
      backend.dialogs.single.complete(PermissionStatus.granted);
      await first;
      expect(await queued, PermissionStatus.notDetermined);
      expect(backend.calls, [SystemPermission.notifications]);
      expect(permissions.failed(SystemPermission.calendar), isTrue);
    },
  );
}

/// A backend whose reads and requests can stop answering altogether.
class _HangingBackend extends _ManualBackend {
  bool hang = false;
  @override
  Future<Map<PermissionPart, PermissionStatus>> statuses() => hang
      ? Completer<Map<PermissionPart, PermissionStatus>>().future
      : super.statuses();
  @override
  Future<Map<PermissionPart, PermissionStatus>> request(
    SystemPermission permission,
  ) => hang
      ? Completer<Map<PermissionPart, PermissionStatus>>().future
      : super.request(permission);
}
