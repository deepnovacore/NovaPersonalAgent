import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/personal/life_host.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/sync/space_sync.dart';
import 'package:nova_mobile/sync/sync_crypto.dart';
import 'package:nova_mobile/ui/devices_page.dart';
import 'package:nova_mobile/ui/sync_pages.dart';
import 'package:nova_mobile/ui/theme.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

void main() {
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
        find.text(language == 'zh' ? '这台设备' : 'This device'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('devices.add')), findsOneWidget);
      expect(find.byKey(const ValueKey('devices.join')), findsOneWidget);
      // Nothing about the sync server but the quiet 高级 entry (board B ③).
      expect(find.byKey(const ValueKey('devices.ownHub')), findsOneWidget);
    });
  }

  testWidgets('with an official hub built in, a Space can still start on the '
      'user\'s own sync server, which its binding keeps', (tester) async {
    // The test binding answers every request 400; this one talks to a relay.
    final overrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = overrides);
    final relay = await tester.runAsync(_FakeRelay.start);
    addTearDown(() => tester.runAsync(relay!.close));
    final host = _CreatingHost();
    addTearDown(host.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: DevicesPage(
          host: host,
          language: 'zh',
          officialHub: 'https://official.example',
        ),
      ),
    );
    await tester.pump();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('devices.ownHub')),
      100,
    );
    await tester.tap(find.byKey(const ValueKey('devices.ownHub')));
    await tester.pumpAndSettle();
    expect(find.text('同步服务器地址'), findsOneWidget);
    expect(find.byKey(const ValueKey('devices.hub.help')), findsOneWidget);
    await tester.enterText(find.byType(TextField), relay!.url);
    await tester.tap(find.text('保存'));
    // Real sockets on one side, the fake clock on the other: turn both.
    for (var i = 0; i < 200 && !host.created.isCompleted; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();

    expect(host.hubs, [relay.url]);
    expect(relay.creates, 1);
    final binding =
        jsonDecode(host.bindings.values['nova.sync.binding.local']!) as Map;
    expect(binding['hub'], relay.url);
    expect(find.text('保存恢复码'), findsOneWidget);
  });

  testWidgets('「添加设备」still uses the official hub without asking', (
    tester,
  ) async {
    final host = _CreatingHost(record: true);
    addTearDown(host.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: DevicesPage(
          host: host,
          language: 'zh',
          officialHub: 'https://official.example',
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('devices.add')));
    await tester.pump();
    expect(find.text('同步服务器地址'), findsNothing);
    expect(host.hubs, ['https://official.example']);
  });

  testWidgets('skipping the recovery code asks once more', (tester) async {
    final code = newRecoveryCode();
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                showRecoveryCode(context, code: code, language: 'zh'),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('保存恢复码'), findsOneWidget);
    expect(
      find.text('${code.substring(0, 4)}  ${code.substring(4, 8)}'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('recovery.skip')));
    await tester.pumpAndSettle();
    expect(find.text('跳过后不能再查看'), findsOneWidget);
    await tester.tap(find.text('回去保存'));
    await tester.pumpAndSettle();
    expect(find.text('保存恢复码'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('recovery.skip')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('recovery.skip.confirm')));
    await tester.pumpAndSettle();
    expect(find.text('保存恢复码'), findsNothing);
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
}

class _MemoryBindings implements BindingStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String? value) async =>
      value == null ? values.remove(key) : values[key] = value;
}

/// Creates the Space the way the host does, minus the ledger: a binding in
/// memory, on whatever hub the page chose.
class _CreatingHost extends LifeHost {
  _CreatingHost({this.record = false})
    : super(repository: LocalLife(MemoryLifePersistence()));
  final bool record;
  final hubs = <String>[];
  final bindings = _MemoryBindings();
  final created = Completer<void>();

  @override
  Future<String> createSyncedSpace(String hubUrl) async {
    hubs.add(hubUrl);
    if (record) throw StateError('recorded only');
    try {
      final (_, code) = await SpaceSync.create(
        localSpace: syncSpaceId,
        hubUrl: hubUrl,
        store: bindings,
        directory: Directory.systemTemp.createTempSync('nova-devices-'),
      );
      return code;
    } finally {
      created.complete();
    }
  }
}

/// Accepts a new chain Space, like the relay does.
class _FakeRelay {
  _FakeRelay(this._server) {
    _server.listen((request) async {
      await request.drain<void>();
      if (request.method == 'POST' && request.uri.path == '/v1/chain/spaces') {
        creates++;
      }
      request.response
        ..persistentConnection = false
        ..headers.contentType = ContentType.json
        ..write('{}');
      await request.response.close();
    });
  }
  static Future<_FakeRelay> start() async =>
      _FakeRelay(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
  final HttpServer _server;
  int creates = 0;
  String get url => 'http://127.0.0.1:${_server.port}';
  Future<void> close() => _server.close(force: true);
}
