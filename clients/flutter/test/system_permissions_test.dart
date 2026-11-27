import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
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
    'calendar off with reminders undecided can still ask for reminders',
    () async {
      final backend = _ManualBackend()
        ..current.addAll({
          PermissionPart.calendar: PermissionStatus.denied,
          PermissionPart.reminders: PermissionStatus.notDetermined,
        });
      final permissions = PermissionCoordinator(
        backend: backend,
        isForeground: () => true,
      );
      await permissions.refresh();
      expect(
        permissions.status(SystemPermission.calendar),
        PermissionStatus.notDetermined,
      );
      final asked = permissions.request(SystemPermission.calendar);
      await pumpEventQueue();
      expect(backend.calls, [SystemPermission.calendar]);
      backend.dialogs.single.complete(PermissionStatus.granted);
      // Reminders now on; calendar still off, so the row is off.
      expect(await asked, PermissionStatus.denied);
      expect(
        permissions.part(PermissionPart.reminders),
        PermissionStatus.granted,
      );
      // Nothing left to ask: Settings is the way now.
      expect(
        await permissions.request(SystemPermission.calendar),
        PermissionStatus.denied,
      );
      expect(backend.calls, hasLength(1));
    },
  );

  test('a row combines its parts, most actionable first', () async {
    Future<PermissionStatus> row(PermissionStatus a, PermissionStatus b) async {
      final backend = _ManualBackend()
        ..current.addAll({
          PermissionPart.calendar: a,
          PermissionPart.reminders: b,
        });
      final permissions = PermissionCoordinator(
        backend: backend,
        isForeground: () => true,
      );
      await permissions.refresh();
      return permissions.status(SystemPermission.calendar);
    }

    const s = PermissionStatus.values;
    final [undecided, granted, denied, restricted, _] = s;
    expect(await row(granted, granted), granted);
    expect(await row(denied, undecided), undecided);
    expect(await row(restricted, undecided), undecided);
    expect(await row(restricted, denied), denied);
    expect(await row(granted, restricted), restricted);
    expect(await row(granted, denied), denied);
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
}
