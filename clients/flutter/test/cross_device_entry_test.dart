import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/background_owner.dart';
import 'package:nova_mobile/sync/device_mention.dart';
import 'package:nova_mobile/sync/device_targets.dart';
import 'package:nova_mobile/sync/owner_prefs.dart';
import 'package:nova_mobile/sync/space_sync.dart';
import 'package:nova_mobile/sync/space_task_runner.dart';
import 'package:nova_mobile/ui/device_picker_sheet.dart';
import 'package:nova_mobile/ui/new_task_sheet.dart';
import 'package:nova_mobile/ui/task_device_filter.dart';
import 'package:nova_mobile/ui/theme.dart';

import 'devices_page_test.dart' show MemoryBindingStore;

// Board cross-device-1206 and its review: the shared device list, the owner
// choices' own copy, "@" parsing edge cases, and the new pickers.

SpaceDevice _d(
  String device,
  String name, {
  String kind = 'desktop',
  bool here = false,
  DateTime? seen,
}) => (device: device, name: name, kind: kind, here: here, seen: seen);

void main() {
  group('"@" parsing', () {
    test('a name whose lower case is longer (İ) neither throws nor cuts', () {
      const targets = <DelegateTarget>[
        (device: 'd-ist', name: 'İstanbul PC', kind: 'desktop'),
      ];
      final m = parseDeviceMention('@İstanbul PC 跑测试', targets)!;
      expect((m.target.device, m.goal), ('d-ist', '跑测试'));
      expect(parseDeviceMention('@i̇stanbul pc 跑测试', targets), isNull);
    });

    test('a space after a shorter name keeps the menu for a longer one', () {
      const targets = <DelegateTarget>[
        (device: 'a', name: 'MacBook', kind: 'desktop'),
        (device: 'b', name: 'MacBook Pro', kind: 'desktop'),
      ];
      expect(mentionCandidates('@MacBook ', targets).map((t) => t.device), [
        'b',
      ]);
      expect(mentionCandidates('@MacBook Pro ', targets), isEmpty);
    });
  });

  group('device list', () {
    test('two devices with one name each get a short id', () {
      final list = spaceDevices(
        self: 'me',
        selfKind: 'phone',
        members: ['me', 'abcd1', 'wxyz2'],
        names: {'abcd1': 'iPhone', 'wxyz2': 'iPhone'},
      );
      expect(list.skip(1).map((d) => d.name), [
        'iPhone (ABCD)',
        'iPhone (WXYZ)',
      ]);
      final targets = delegateTargets(list);
      expect(
        parseDeviceMention('@iPhone (WXYZ) 订花', targets)!.target.device,
        'wxyz2',
      );
    });

    test('the automatic pick leads the delegate targets', () {
      final now = DateTime.now();
      final devices = [
        _d('me', 'iPhone', kind: 'phone', here: true),
        _d('a', 'Air', seen: now.subtract(const Duration(days: 1))),
        _d('b', 'Studio', seen: now),
      ];
      expect(delegateTargets(devices).map((t) => t.device), ['b', 'a']);
    });
  });

  group('owner choices', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('owner');
      OwnerPrefsStore.reset();
    });
    tearDown(() async {
      if (dir.existsSync()) await dir.delete(recursive: true);
    });

    test('quick changes in a row all land, the last one wins', () async {
      final store = OwnerPrefsStore.of(dir);
      await Future.wait([
        store.set(BackgroundWork.all, 'a'),
        store.set(BackgroundWork.extraction, 'b'),
        store.set(BackgroundWork.all, 'c'),
      ]);
      OwnerPrefsStore.reset();
      final again = OwnerPrefsStore.of(dir);
      expect(again.of(BackgroundWork.all), 'c');
      expect(again.of(BackgroundWork.extraction), 'b');
      expect(dir.listSync().where((f) => f.path.endsWith('.writing')), isEmpty);
    });

    test('leaving the Space forgets them, on disk and in memory', () async {
      await OwnerPrefsStore.of(dir).set(BackgroundWork.all, 'a');
      final bindings = MemoryBindingStore();
      await SpaceSync.unbind('local', bindings, directory: dir);
      expect(File('${dir.path}/owner-preference.json').existsSync(), isFalse);
      expect(OwnerPrefsStore.of(dir).of(BackgroundWork.all), 'auto');
    });
  });

  group('pickers', () {
    Widget app(Widget child) => MaterialApp(
      theme: novaTheme(),
      home: Scaffold(body: child),
    );

    testWidgets('a device that cannot do the work is shown but not taken', (
      tester,
    ) async {
      String? picked = 'unset';
      await tester.pumpWidget(
        app(
          Builder(
            builder: (context) => TextButton(
              onPressed: () async => picked = await pickDeviceSheet(
                context,
                title: 'Memories',
                current: 'auto',
                keyPrefix: 'p',
                options: [
                  automaticOption('en', null),
                  deviceOption(
                    _d('me', 'iPhone', here: true),
                    'en',
                    disabled: 'No memory models here',
                  ),
                  deviceOption(_d('mac', 'Mac', seen: DateTime.now()), 'en'),
                ],
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('No memory models here'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('p:me')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('p:me')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('p:mac')));
      await tester.pumpAndSettle();
      expect(picked, 'mac');
    });

    testWidgets('the task filter names the device chosen and picks another', (
      tester,
    ) async {
      String? value;
      final devices = [
        _d('me', 'iPhone', kind: 'phone', here: true),
        _d('mac', 'MacBook Pro'),
      ];
      await tester.pumpWidget(
        app(
          StatefulBuilder(
            builder: (context, setState) => TaskDeviceFilter(
              devices: devices,
              value: value,
              language: 'en',
              onChanged: (v) => setState(() => value = v),
            ),
          ),
        ),
      );
      expect(find.text('All devices'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('tasks.device-filter')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('tasks.device-filter:mac')));
      await tester.pumpAndSettle();
      expect(value, 'mac');
      expect(find.text('MacBook Pro'), findsOneWidget);
    });

    testWidgets('a new task starts only with something to do, and goes where '
        'it was sent', (tester) async {
      NewTaskRequest? request;
      final devices = [
        _d('me', 'iPhone', kind: 'phone', here: true),
        _d('mac', 'MacBook Pro', seen: DateTime.now()),
      ];
      await tester.pumpWidget(
        app(
          Builder(
            builder: (context) => TextButton(
              onPressed: () async => request = await showNewTaskSheet(
                context,
                devices: devices,
                language: 'en',
              ),
              child: const Text('new'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('new'));
      await tester.pumpAndSettle();
      expect(find.text('Goes to MacBook Pro now'), findsOneWidget);
      await tester.tap(find.text('Start'));
      await tester.pumpAndSettle();
      expect(request, isNull, reason: 'nothing to do yet');
      await tester.enterText(
        find.byKey(const ValueKey('newtask.goal')),
        'Sort Downloads',
      );
      await tester.enterText(
        find.byKey(const ValueKey('newtask.acceptance')),
        'A list',
      );
      await tester.tap(find.byKey(const ValueKey('newtask.device')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('newtask.device:me')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Start'));
      await tester.pumpAndSettle();
      expect(request!.goal, 'Sort Downloads');
      expect(request!.acceptance, ['A list']);
      expect(request!.target, 'me');
    });
  });
}
