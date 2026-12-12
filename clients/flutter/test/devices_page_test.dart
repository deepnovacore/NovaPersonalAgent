import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/personal/life_host.dart';
import 'package:nova_mobile/ledger/ledger.dart' show LedgerFailure;
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/sync/hub_client.dart';
import 'package:nova_mobile/sync/sync_crypto.dart';
import 'package:nova_mobile/ui/devices_page.dart';
import 'package:nova_mobile/ui/my_overview.dart';
import 'package:nova_mobile/ui/sync_pages.dart';
import 'package:nova_mobile/ui/sync_server_page.dart';
import 'package:nova_mobile/sync/space_sync.dart';
import 'package:nova_mobile/ui/theme.dart';
import 'local_life_test.dart' show MemoryLifePersistence;
import 'support/offline_space_sync.dart';

void main() {
  test('two other devices with one name are told apart by a short id', () {
    String label(String d) => memberLabel(
      self: 'me00',
      device: d,
      members: ['me00', 'abcd1', 'wxyz2', 'mac9'],
      names: {
        'me00': 'iPhone',
        'abcd1': 'iPhone',
        'wxyz2': 'iphone',
        'mac9': 'Mac',
      },
      language: 'en',
    );
    expect(label('me00'), 'This device');
    expect(label('abcd1'), 'iPhone (ABCD)');
    expect(label('wxyz2'), 'iphone (WXYZ)');
    expect(label('mac9'), 'Mac');
    expect(label('gone7'), 'Device GONE', reason: 'not named yet');
    expect(
      memberLabel(
        self: 'me00',
        device: 'abcd2y',
        members: ['me00', 'abcd1x', 'abcd2y'],
        names: {'abcd1x': 'Mac', 'abcd2y': 'Mac'},
        language: 'en',
      ),
      'Mac (ABCD2)',
    );
  });

  for (final language in ['zh', 'en']) {
    testWidgets('a local-only Space lists this device and offers to add one '
        '($language)', (tester) async {
      final host = LifeHost(repository: LocalLife(MemoryLifePersistence()));
      addTearDown(host.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: DevicesPage(host: host, language: language),
        ),
      );
      await tester.pump();
      expect(
        find.text(language == 'zh' ? '本机' : 'This device'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('devices.add')), findsOneWidget);
      expect(find.byKey(const ValueKey('devices.join')), findsOneWidget);
      // No sync state while all is well (board B ③); the server stays under
      // Advanced, chosen before sync is on (board official-hub-1205 A①).
      expect(find.textContaining('连不上'), findsNothing);
      expect(find.byKey(const ValueKey('devices.server')), findsOneWidget);
      // The phone's own task log lives with its tasks, not with devices.
      expect(find.text(language == 'zh' ? '执行记录' : 'Activity'), findsNothing);
      expect(
        find.text(language == 'zh' ? '扫码连接电脑' : 'Scan to connect a computer'),
        findsOneWidget,
      );
      // Alone, there is nobody to hand background work to (board
      // cross-device-1206 ①D).
      expect(find.byKey(const ValueKey('devices.owner.all')), findsNothing);
      expect(
        find.byKey(const ValueKey('devices.owner.extraction')),
        findsNothing,
      );
    });
  }

  for (final language in ['zh', 'en']) {
    testWidgets('a sync server too old for phone sources and Days says so '
        'in one line, and only then ($language)', (tester) async {
      final host = LifeHost(repository: LocalLife(MemoryLifePersistence()));
      addTearDown(host.dispose);
      // The host disposes its link.
      final link = (await tester.runAsync(offlineSpaceSync))!;
      host.sync = link;
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: DevicesPage(host: host, language: language),
        ),
      );
      await tester.pump();
      final line = find.byKey(const ValueKey('devices.hubOutdated'));
      expect(line, findsNothing);
      link.noteHubMissing({'sources', 'derived'});
      await tester.pump();
      expect(line, findsOneWidget);
      expect(
        find.text(
          language == 'zh'
              ? '加密服务器版本过旧：手机的原料和电脑整理的朝暮、画像暂时无法跨设备同步，其他功能不受影响。'
              : 'The sync server is out of date: phone sources and the computer’s Days and profile can’t sync across devices yet. Other features are unaffected.',
        ),
        findsOneWidget,
      );
      link.noteHubMissing({});
      await tester.pump();
      expect(line, findsNothing);
    });
  }

  test('a sync failure is named by what went wrong', () {
    expect(
      syncFailureText(const HubFailure('unreachable'), 'zh'),
      '无法连接同步服务器，请联网后重试',
    );
    expect(
      syncFailureText(const HubFailure('space_full', 409), 'zh'),
      '同步服务器拒绝了请求（space_full）',
    );
    expect(
      syncFailureText(StateError('ledger_unavailable'), 'zh'),
      '本机数据尚未就绪，请稍后重试',
    );
    expect(
      syncFailureText(const LedgerFailure('ledger_read_only'), 'en'),
      'This device’s data isn’t ready yet. Try again shortly.',
    );
  });

  testWidgets('a local failure to turn sync on is not reported as offline', (
    tester,
  ) async {
    // An injected repository has no ledger: creating the Space fails here,
    // with the hub never asked.
    final host = LifeHost(
      repository: LocalLife(MemoryLifePersistence()),
      syncPrefs: MemoryBindingStore(),
    );
    addTearDown(host.dispose);
    await host.chooseHub('https://sync.example.org');
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: DevicesPage(host: host),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('devices.add')));
    await tester.pumpAndSettle();
    expect(find.textContaining('连不上'), findsNothing);
    expect(find.text('本机数据尚未就绪，请稍后重试'), findsOneWidget);
  });

  testWidgets('a saved binding that cannot be read yet is never built over', (
    tester,
  ) async {
    final host = _UnreadableBindingHost();
    addTearDown(host.dispose);
    await host.chooseHub('https://sync.example.org');
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: DevicesPage(host: host),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('devices.add')));
    await tester.pumpAndSettle();
    expect(host.created, isFalse);
    expect(find.text('本机数据尚未就绪，请稍后重试'), findsOneWidget);
  });

  testWidgets('the main buttons grow with large text instead of clipping', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final host = LifeHost(repository: LocalLife(MemoryLifePersistence()));
    addTearDown(host.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 900),
            textScaler: TextScaler.linear(2),
          ),
          child: DevicesPage(host: host, language: 'en'),
        ),
      ),
    );
    await tester.pump();
    final join = find.byKey(const ValueKey('devices.join'));
    final label = find.descendant(of: join, matching: find.byType(Text));
    expect(
      tester.getSize(join).height,
      greaterThanOrEqualTo(tester.getSize(label).height),
    );
    expect(tester.getSize(join).height, greaterThan(50));
    expect(tester.takeException(), isNull);
  });

  testWidgets('an address is kept only once it answers like a hub', (
    tester,
  ) async {
    final prefs = MemoryBindingStore();
    final host = LifeHost(
      repository: LocalLife(MemoryLifePersistence()),
      syncPrefs: prefs,
    );
    addTearDown(host.dispose);
    final answers = <String, bool>{
      'https://example.org': false,
      'https://sync.example.org/space': true,
    };
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: SyncServerPage(host: host, probe: (url) async => answers[url]!),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('server.own')));
    await tester.pump();
    final field = find.byKey(const ValueKey('server.url'));
    await tester.enterText(field, 'https://example.org/');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(find.text('连不上，或者这不是 NearSide 的同步服务器'), findsOneWidget);
    expect(host.hubChoice, isNull);
    await tester.enterText(field, 'https://sync.example.org/space');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(find.text('✓ 可以连接'), findsOneWidget);
    expect(host.hubChoice, 'https://sync.example.org/space');
    expect(
      await prefs.read('nova.sync.hub.${host.syncSpaceId}'),
      'https://sync.example.org/space',
    );
  });

  testWidgets(
    'a check still out when the default is picked keeps the default',
    (tester) async {
      final host = LifeHost(
        repository: LocalLife(MemoryLifePersistence()),
        syncPrefs: MemoryBindingStore(),
      );
      addTearDown(host.dispose);
      final answer = Completer<bool>();
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: SyncServerPage(host: host, probe: (_) => answer.future),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('server.own')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('server.url')),
        'https://sync.example.org',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('server.default')));
      await tester.pump();
      answer.complete(true);
      await tester.pump();
      expect(host.hubChoice, isNull);
    },
    skip: configuredHub.isEmpty,
  );

  testWidgets('going back with the field focused keeps the address once it '
      'answers', (tester) async {
    final host = LifeHost(
      repository: LocalLife(MemoryLifePersistence()),
      syncPrefs: MemoryBindingStore(),
    );
    addTearDown(host.dispose);
    final answer = Completer<bool>();
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) =>
                    SyncServerPage(host: host, probe: (_) => answer.future),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('server.own')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('server.url')),
      'https://sync.example.org/',
    );
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    var saved = false;
    unawaited(host.hubSaving.then((_) => saved = true));
    await tester.pump();
    expect(saved, isFalse, reason: 'the opener waits for the check');
    answer.complete(true);
    await tester.pump();
    expect(saved, isTrue);
    expect(host.hubChoice, 'https://sync.example.org');
  });

  testWidgets(
    'switching to the default while typing keeps the default',
    (tester) async {
      final host = LifeHost(
        repository: LocalLife(MemoryLifePersistence()),
        syncPrefs: MemoryBindingStore(),
      );
      addTearDown(host.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: SyncServerPage(host: host, probe: (_) async => true),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('server.own')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('server.url')),
        'https://sync.example.org',
      );
      await tester.tap(find.byKey(const ValueKey('server.default')));
      await tester.pumpAndSettle();
      expect(host.hubChoice, isNull);
    },
    skip: configuredHub.isEmpty,
  );

  test('a source build with no server names none', () {
    expect(hubName('', 'zh'), '');
  });

  testWidgets('emptying the address forgets the one kept before', (
    tester,
  ) async {
    final prefs = MemoryBindingStore();
    final host = LifeHost(
      repository: LocalLife(MemoryLifePersistence()),
      syncPrefs: prefs,
    );
    addTearDown(host.dispose);
    await host.chooseHub('https://sync.example.org');
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: SyncServerPage(host: host, probe: (_) async => true),
      ),
    );
    await tester.enterText(find.byKey(const ValueKey('server.url')), '');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(host.hubChoice, isNull);
  });

  test('a recovery code waits until saved', () async {
    final prefs = MemoryBindingStore();
    await prefs.write('nova.sync.recovery.local', 'CODE');
    final host = LifeHost(
      repository: LocalLife(MemoryLifePersistence()),
      syncPrefs: prefs,
    );
    addTearDown(host.dispose);
    await host.readSyncPrefs();
    expect(host.pendingRecovery, 'CODE');
    await host.recoverySaved();
    expect(host.pendingRecovery, isNull);
    expect(await prefs.read('nova.sync.recovery.local'), isNull);
  });

  testWidgets('the recovery code page answers saved, and back keeps it', (
    tester,
  ) async {
    final code = newRecoveryCode();
    final answers = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => answers.add(
              await showRecoveryCode(context, code: code, language: 'zh'),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(
      find.text('${code.substring(0, 4)}  ${code.substring(4, 8)}'),
      findsOneWidget,
    );
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('recovery.saved')));
    await tester.pumpAndSettle();
    expect(answers, [false, true]);
  });

  test('recovery codes avoid look-alike letters', () {
    for (var i = 0; i < 200; i++) {
      final code = newRecoveryCode();
      expect(code, hasLength(24));
      expect(code, isNot(matches(RegExp('[01OIL]'))));
      expect(parseRecoveryCode(formatRecoveryCode(code).toLowerCase()), code);
    }
    // Codes issued before L was dropped still work.
    expect(parseRecoveryCode('LLLL-AAAA-BBBB-CCCC-DDDD-EEEE'), isNotNull);
  });

  group('the Me device card', () {
    final now = DateTime(2026, 12, 5, 12);
    MyDeviceStatus? status(
      List<String> others,
      Map<String, ({DateTime at, String? kind})> seen,
    ) => myDeviceStatusOf(
      others: others,
      seen: seen,
      label: (d) => 'name of $d',
      now: now,
    );

    test('no other member: no computer yet', () {
      final s = status(const [], const {});
      expect(s, isNotNull);
      expect(s!.name, isNull);
    });

    test('kinds not read yet: no card, not an offline computer', () {
      expect(status(const ['phone2'], const {}), isNull);
    });

    test('only phones: no computer yet', () {
      final s = status(const ['phone2'], {'phone2': (at: now, kind: 'phone')});
      expect(s!.name, isNull);
    });

    test('a member of unknown kind is not a computer', () {
      final s = status(const ['old'], {'old': (at: now, kind: null)});
      expect(s!.name, isNull);
    });

    test('the most recently seen desktop, online within five minutes', () {
      final s = status(
        const ['mac', 'imac', 'phone2'],
        {
          'mac': (
            at: now.subtract(const Duration(minutes: 2)),
            kind: 'desktop',
          ),
          'imac': (at: now.subtract(const Duration(hours: 1)), kind: 'desktop'),
          'phone2': (at: now, kind: 'phone'),
        },
      );
      expect(s!.name, 'name of mac');
      expect(s.online, isTrue);
      final later = status(
        const ['imac'],
        {'imac': (at: now.subtract(const Duration(hours: 1)), kind: 'desktop')},
      );
      expect(later!.online, isFalse);
      expect(later.lastSeen, now.subtract(const Duration(hours: 1)));
    });
  });
  for (final (choice, removed) in [('移除', true), ('取消', false)]) {
    testWidgets('removing a device asks first: $choice', (tester) async {
      bool? answer;
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async => answer = await confirmDeviceRemoval(
                context,
                name: 'Mac',
                language: 'zh',
              ),
              child: const Text('go'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.textContaining('移除「Mac」？'), findsOneWidget);
      await tester.tap(find.text(choice));
      await tester.pumpAndSettle();
      expect(answer, removed);
    });
  }
}

class MemoryBindingStore implements BindingStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String? value) async =>
      value == null ? values.remove(key) : values[key] = value;
}

/// A Space whose saved binding is there but cannot be adopted now (keychain
/// locked, ledger not open).
class _UnreadableBindingHost extends LifeHost {
  _UnreadableBindingHost()
    : super(
        repository: LocalLife(MemoryLifePersistence()),
        syncPrefs: MemoryBindingStore(),
      );
  bool created = false;
  @override
  Future<bool> adoptSavedBinding() async =>
      throw StateError('ledger_unavailable');
  @override
  Future<String> createSyncedSpace(String hubUrl) async {
    created = true;
    throw StateError('created');
  }
}
