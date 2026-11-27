import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoTextField;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/provider_credentials.dart';
import 'package:nova_mobile/mcp/mcp_client.dart';
import 'package:nova_mobile/mcp/mcp_hub.dart';
import 'package:nova_mobile/ui/mcp_page.dart';
import 'package:nova_mobile/ui/provider_credentials_sheet.dart';
import 'package:nova_mobile/ui/theme.dart';

/// Cannot be read; records any write it is asked to make.
class _ReadRefused extends FlutterSecureStorage {
  _ReadRefused();
  final writes = <String?>[];

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => throw PlatformException(code: 'keychain');

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => writes.add(value);
}

/// Reads fine, refuses every write: a keychain that has gone read-only.
class _WriteRefused extends FlutterSecureStorage {
  _WriteRefused();

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => throw PlatformException(code: 'keychain');
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('the key field for a known provider says where to get a key', (
    tester,
  ) async {
    Future<void> open(String endpoint) async {
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey(endpoint),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showProviderCredentials(
                  context,
                  ProviderCredentials(),
                  endpoint: endpoint,
                  language: 'zh',
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
    }

    await open(McpHub.bailianEndpoint);
    expect(find.byKey(const ValueKey('credential.keyLink')), findsOneWidget);
    expect(find.text('还没有 Key？去获取'), findsOneWidget);
    await open('https://models.example.com/v1');
    expect(find.byKey(const ValueKey('credential.keyLink')), findsNothing);
  });

  test(
    'removing a server never saves an empty list over unreadable storage',
    () async {
      final storage = _ReadRefused();
      final hub = McpHub(
        directory: () async => Directory.systemTemp,
        bailianKey: () async => null,
        storage: storage,
      );
      addTearDown(hub.dispose);
      await expectLater(
        hub.removeServer('cabc123'),
        throwsA(isA<PlatformException>()),
      );
      expect(storage.writes, isEmpty);
    },
  );

  group('custom servers', () {
    late Directory directory;
    setUp(() => directory = Directory.systemTemp.createTempSync('nova-mcp-'));
    tearDown(() => directory.deleteSync(recursive: true));

    Future<void> host(
      WidgetTester tester,
      Widget Function(BuildContext) body,
    ) => tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Scaffold(body: Builder(builder: body)),
      ),
    );

    testWidgets('a removal the keychain refuses is said, not thrown', (
      tester,
    ) async {
      FlutterSecureStorage.setMockInitialValues({
        McpHub.storageKey: jsonEncode([
          {
            'id': 'cabc123',
            'name': 'Mine',
            'endpoint': 'https://mine.example/mcp',
            'headers': <String, String>{},
          },
        ]),
      });
      final hub = McpHub(
        directory: () async => directory,
        bailianKey: () async => null,
        storage: _WriteRefused(),
        connect: (server) => throw const McpFailure('mcp_unreachable'),
      );
      addTearDown(hub.dispose);
      await tester.runAsync(hub.reload);
      final rows = McpServerRows(hub);
      addTearDown(rows.dispose);
      expect(hub.sources.single.server.id, 'cabc123');
      await host(tester, (context) => rows.tile(context, hub.sources.single));
      await tester.tap(find.text('Mine'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('移除'));
      await tester.pumpAndSettle();
      expect(find.text('没能移除，请重试。'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('好'));
      await tester.pumpAndSettle();
      // Nothing changed: the server is still listed.
      expect((await hub.customServers()).single.id, 'cabc123');
    });

    testWidgets('a refused server reopens the form with what was typed', (
      tester,
    ) async {
      FlutterSecureStorage.setMockInitialValues({});
      final hub = McpHub(
        directory: () async => directory,
        bailianKey: () async => null,
        connect: (server) => throw const McpFailure('mcp_unauthorized'),
      );
      addTearDown(hub.dispose);
      final rows = McpServerRows(hub);
      addTearDown(rows.dispose);
      await host(
        tester,
        (context) => TextButton(
          onPressed: () => rows.add(context),
          child: const Text('add'),
        ),
      );
      await tester.tap(find.text('add'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('mcp-name')), 'Mine');
      await tester.enterText(
        find.byKey(const ValueKey('mcp-address')),
        'https://mine.example/mcp',
      );
      await tester.tap(find.text('添加').last);
      await tester.pumpAndSettle();
      expect(find.text('服务器拒绝了访问，检查访问令牌。'), findsOneWidget);
      CupertinoTextField field(String key) =>
          tester.widget<CupertinoTextField>(find.byKey(ValueKey(key)));
      expect(field('mcp-name').controller!.text, 'Mine');
      expect(field('mcp-address').controller!.text, 'https://mine.example/mcp');
      await tester.tap(find.text('取消'));
      // No timer is left to dispose the fields later.
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('mcp-name')), findsNothing);
    });
  });
}
