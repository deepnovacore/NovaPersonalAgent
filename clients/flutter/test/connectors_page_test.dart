import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_mobile/mcp/mcp_client.dart';
import 'package:nova_mobile/mcp/mcp_hub.dart';
import 'package:nova_mobile/permissions/system_permissions.dart';
import 'package:nova_mobile/ui/components.dart';
import 'package:nova_mobile/ui/connectors_page.dart';
import 'package:nova_mobile/ui/mcp_page.dart';
import 'package:nova_mobile/ui/theme.dart';

const _subtitle = '读取你授权的飞书消息，用于近况与时间线。';

/// Mirrors the five states the shell projects from `FeishuHost`.
const _statuses = <FeishuConnectorStatus>[
  (label: '正在读取本机资料…', subtitle: _subtitle, tone: NovaTone.neutral),
  (label: '未连接', subtitle: _subtitle, tone: NovaTone.neutral),
  (label: '等待授权', subtitle: _subtitle, tone: NovaTone.warning),
  (label: '正在同步消息', subtitle: _subtitle, tone: NovaTone.active),
  (label: '已连接', subtitle: _subtitle, tone: NovaTone.success),
];

const _zhStatus = (label: '未连接', subtitle: _subtitle, tone: NovaTone.neutral);

Color _toneColor(NovaTone tone) => switch (tone) {
  NovaTone.active || NovaTone.success => Nova.accent,
  NovaTone.warning => Nova.amber,
  NovaTone.danger => Nova.red,
  NovaTone.neutral => Nova.secondary,
};

/// Grants whatever part of the requested row is still undecided, like the OS
/// dialog answered with Allow.
class _FakeBackend implements PermissionBackend {
  _FakeBackend(this.current);
  final Map<PermissionPart, PermissionStatus> current;
  final requested = <SystemPermission>[];
  @override
  Future<Map<PermissionPart, PermissionStatus>> statuses() async =>
      Map.of(current);
  @override
  Future<Map<PermissionPart, PermissionStatus>> request(
    SystemPermission permission,
  ) async {
    requested.add(permission);
    for (final part in permission.parts) {
      if (current[part] == PermissionStatus.notDetermined) {
        current[part] = PermissionStatus.granted;
      }
    }
    return Map.of(current);
  }
}

const _calendarUndecided = {
  PermissionPart.calendar: PermissionStatus.notDetermined,
  PermissionPart.reminders: PermissionStatus.notDetermined,
};

/// A hub whose built-in Bailian sources fail their refresh with [failure]
/// (null: no key). Its cache folder is real, so it loads outside fake time.
Future<McpHub> _bailianHub(
  WidgetTester tester, {
  required String? failure,
  Map<String, Object?>? searchCache,
}) async {
  final dir = await tester.runAsync(
    () => Directory.systemTemp.createTemp('connectors'),
  );
  addTearDown(() => dir!.delete(recursive: true));
  if (searchCache != null) {
    await tester.runAsync(
      () => File('${dir!.path}/search.json').writeAsString(
        jsonEncode({
          'endpoint': '${McpHub.builtin('sk').first.endpoint}',
          ...searchCache,
        }),
      ),
    );
  }
  final hub = McpHub(
    directory: () async => dir!,
    bailianKey: () async => failure == null ? null : 'sk',
    connect: (_) {
      _connects++;
      throw McpFailure(failure ?? 'mcp_unreachable');
    },
  );
  addTearDown(hub.dispose);
  await tester.runAsync(hub.reload);
  return hub;
}

/// Pages that already read their statuses.
Future<PermissionCoordinator> _permissions(
  Map<PermissionPart, PermissionStatus> current, [
  _FakeBackend? backend,
]) async {
  final permissions = PermissionCoordinator(
    backend: backend ?? _FakeBackend(current),
    isForeground: () => true,
  );
  addTearDown(permissions.dispose);
  await permissions.refresh();
  return permissions;
}

Widget _app({
  FeishuConnectorStatus status = _zhStatus,
  String language = 'zh',
  VoidCallback? onOpenFeishu,
  List<ConnectorItem> system = const [],
  McpHub? hub,
  Future<void> Function()? onAddBailianKey,
}) => MaterialApp(
  theme: novaTheme(),
  home: ConnectorsPage(
    language: language,
    feishuStatus: status,
    onOpenFeishu: onOpenFeishu ?? () {},
    systemServices: system,
    mcpHub: hub,
    onAddBailianKey: onAddBailianKey,
  ),
);

Text _subtitleOf(WidgetTester tester, String id) => tester.widget<Text>(
  find.descendant(
    of: find.byKey(ValueKey('connector.$id')),
    matching: find.byWidgetPredicate(
      (w) =>
          w is Text &&
          w.data != null &&
          w.data != '日历与提醒事项' &&
          w.data != '通知' &&
          w.data != '连接' &&
          w.data != '去开启',
    ),
  ),
);

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('groups are system services, then external services', (
    tester,
  ) async {
    final permissions = await _permissions({
      ..._calendarUndecided,
      PermissionPart.notifications: PermissionStatus.granted,
    });
    await tester.pumpWidget(
      _app(system: systemConnectorItems(permissions, language: 'zh')),
    );
    await tester.pumpAndSettle();
    expect(find.text('连接器'), findsOneWidget);
    final system = tester.getTopLeft(find.text('系统服务')).dy;
    final external = tester.getTopLeft(find.text('外部服务')).dy;
    expect(system, lessThan(external));
    expect(find.text('日历与提醒事项'), findsOneWidget);
    expect(find.text('通知'), findsOneWidget);
    expect(find.text('飞书'), findsOneWidget);
    // Nothing that does not work yet.
    for (final absent in ['定位', '照片', 'Notion']) {
      expect(find.text(absent), findsNothing);
    }

    await tester.pumpWidget(
      _app(
        language: 'en',
        system: systemConnectorItems(permissions, language: 'en'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('System services'), findsOneWidget);
    expect(find.text('External services'), findsOneWidget);
    expect(find.text('Calendar & reminders'), findsOneWidget);
    expect(find.text('Notifications'), findsOneWidget);
  });

  testWidgets('each permission state has its own subtitle and control', (
    tester,
  ) async {
    final backend = _FakeBackend({
      ..._calendarUndecided,
      PermissionPart.notifications: PermissionStatus.denied,
    });
    final permissions = await _permissions(backend.current, backend);
    var settings = 0;
    Widget page() => ListenableBuilder(
      listenable: permissions,
      builder: (_, _) => _app(
        system: systemConnectorItems(
          permissions,
          language: 'zh',
          onOpenSettings: () => settings++,
        ),
      ),
    );
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();

    // Not requested: a Connect button, which asks right then.
    expect(find.byKey(const ValueKey('connector.connect.calendar')), findsOne);
    expect(find.text('你问到日程或提醒时读取，改动前先问你。'), findsOneWidget);
    // Denied: amber note and a way to the system page.
    final off = _subtitleOf(tester, 'notifications');
    expect(off.data, '已在系统设置里关闭');
    expect(off.style?.color, Nova.amber);
    await tester.tap(
      find.byKey(const ValueKey('connector.turn_on.notifications')),
    );
    expect(settings, 1);

    await tester.tap(find.byKey(const ValueKey('connector.connect.calendar')));
    await tester.pumpAndSettle();
    expect(backend.requested, [SystemPermission.calendar]);
    // Granted: green "Connected", no control.
    final on = _subtitleOf(tester, 'calendar');
    expect(on.data, '已连接');
    expect(on.style?.color, Nova.ok);
    expect(
      find.byKey(const ValueKey('connector.connect.calendar')),
      findsNothing,
    );
  });

  testWidgets('calendar off but reminders undecided still offers Connect, '
      'then names the part that is off', (tester) async {
    final backend = _FakeBackend({
      PermissionPart.calendar: PermissionStatus.denied,
      PermissionPart.reminders: PermissionStatus.notDetermined,
    });
    final permissions = await _permissions(backend.current, backend);
    var settings = 0;
    await tester.pumpWidget(
      ListenableBuilder(
        listenable: permissions,
        builder: (_, _) => _app(
          system: systemConnectorItems(
            permissions,
            language: 'zh',
            onOpenSettings: () => settings++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // Reminders can still be asked right here.
    await tester.tap(find.byKey(const ValueKey('connector.connect.calendar')));
    await tester.pumpAndSettle();
    expect(backend.requested, [SystemPermission.calendar]);
    expect(
      permissions.part(PermissionPart.reminders),
      PermissionStatus.granted,
    );
    // Now only calendar is off: the row says so and opens Settings.
    final off = _subtitleOf(tester, 'calendar');
    expect(off.data, '日历已在系统设置里关闭');
    expect(off.style?.color, Nova.amber);
    await tester.tap(find.byKey(const ValueKey('connector.turn_on.calendar')));
    expect(settings, 1);
  });

  test('the note names reminders when only reminders are off', () async {
    final permissions = await _permissions({
      PermissionPart.calendar: PermissionStatus.granted,
      PermissionPart.reminders: PermissionStatus.denied,
    });
    final zh = systemConnectorItems(permissions, language: 'zh').single;
    expect(zh.access, ConnectorAccess.turnedOff);
    expect(zh.note, '提醒事项已在系统设置里关闭');
    final en = systemConnectorItems(permissions, language: 'en').single;
    expect(en.note, 'Reminders turned off in system Settings');
    // Both off: the plain line, no part named.
    final both = await _permissions({
      PermissionPart.calendar: PermissionStatus.denied,
      PermissionPart.reminders: PermissionStatus.denied,
    });
    expect(systemConnectorItems(both, language: 'zh').single.note, isNull);
  });

  testWidgets('restricted says so and offers nothing to tap', (tester) async {
    final permissions = await _permissions({
      PermissionPart.calendar: PermissionStatus.granted,
      PermissionPart.reminders: PermissionStatus.restricted,
      PermissionPart.notifications: PermissionStatus.restricted,
    });
    await tester.pumpWidget(
      _app(system: systemConnectorItems(permissions, language: 'zh')),
    );
    await tester.pumpAndSettle();
    expect(_subtitleOf(tester, 'calendar').data, '提醒事项受系统限制，无法开启');
    expect(_subtitleOf(tester, 'notifications').data, '受系统限制，无法开启');
    for (final id in ['calendar', 'notifications']) {
      expect(find.byKey(ValueKey('connector.turn_on.$id')), findsNothing);
      expect(find.byKey(ValueKey('connector.connect.$id')), findsNothing);
    }
    await tester.pumpWidget(
      _app(
        language: 'en',
        system: systemConnectorItems(permissions, language: 'en'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Restricted on this device'), findsOneWidget);
    expect(find.text('Reminders restricted on this device'), findsOneWidget);
  });

  testWidgets('a permission this platform does not manage has no row', (
    tester,
  ) async {
    final permissions = await _permissions({});
    expect(systemConnectorItems(permissions, language: 'zh'), isEmpty);
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    expect(find.text('系统服务'), findsNothing);
    expect(find.text('外部服务'), findsOneWidget);
  });

  testWidgets('a plain system row opens its page', (tester) async {
    var opened = 0;
    await tester.pumpWidget(
      _app(
        system: [
          ConnectorItem(
            id: 'phone_input',
            title: '手机采集与授权',
            icon: LucideIcons.smartphone,
            detail: '手动提交内容',
            onTap: () => opened++,
          ),
        ],
      ),
    );
    await tester.tap(find.text('手机采集与授权'));
    expect(opened, 1);
  });

  testWidgets('renders the five projected Feishu statuses with label, '
      'subtitle and tone', (tester) async {
    for (final status in _statuses) {
      await tester.pumpWidget(_app(status: status));
      await tester.pumpAndSettle();
      expect(find.text(status.subtitle), findsOneWidget);
      final label = tester.widget<Text>(
        find.descendant(
          of: find.byType(NovaStatusChip),
          matching: find.text(status.label),
        ),
      );
      expect(label.style?.color, _toneColor(status.tone));
    }
  });

  testWidgets('tapping the Feishu row opens the connector settings', (
    tester,
  ) async {
    var opened = 0;
    await tester.pumpWidget(_app(onOpenFeishu: () => opened++));
    await tester.tap(find.text('飞书'));
    await tester.pump();
    expect(opened, 1);
  });

  testWidgets('custom connectors and the Bailian footer come with the hub', (
    tester,
  ) async {
    final hub = McpHub(
      directory: () async => Directory.systemTemp,
      bailianKey: () async => null,
    );
    addTearDown(hub.dispose);
    var keys = 0;
    await tester.pumpWidget(
      _app(hub: hub, onAddBailianKey: () async => keys++),
    );
    await tester.pumpAndSettle();
    expect(find.text('添加自定义连接器'), findsOneWidget);
    expect(find.text('联网搜索、高德地图随百炼密钥提供。现在没有百炼密钥，点这里填一把。'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('connectors.bailian')));
    expect(keys, 1);

    await tester.tap(find.text('添加自定义连接器'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mcp-address')), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    // Without a hub (paired computer) neither appears.
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    expect(find.text('添加自定义连接器'), findsNothing);
    expect(find.byKey(const ValueKey('connectors.bailian')), findsNothing);
  });

  testWidgets('an unreachable Bailian service offers a retry, not the key', (
    tester,
  ) async {
    final hub = await _bailianHub(tester, failure: 'mcp_unreachable');
    var keys = 0;
    await tester.pumpWidget(
      _app(hub: hub, onAddBailianKey: () async => keys++),
    );
    await tester.pump();
    expect(find.text('联网搜索、高德地图随百炼密钥提供。连不上，点这里重试。'), findsOneWidget);
    expect(find.text('正在连接…'), findsNothing);
    final before = _connects;
    await tester.tap(find.byKey(const ValueKey('connectors.bailian')));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    // The hub was asked again; the key field was not opened.
    expect(_connects, greaterThan(before));
    expect(keys, 0);

    await tester.pumpWidget(_app(language: 'en', hub: hub));
    await tester.pump();
    expect(
      find.text(
        'Web search and Amap come with a Bailian key. Can’t reach it. Tap to retry.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('a key the service has not switched on points to Bailian', (
    tester,
  ) async {
    final hub = await _bailianHub(tester, failure: 'mcp_not_found');
    var keys = 0;
    await tester.pumpWidget(
      _app(hub: hub, onAddBailianKey: () async => keys++),
    );
    await tester.pump();
    expect(find.text('联网搜索、高德地图随百炼密钥提供。密钥已填，但还没开通，点这里去百炼开通。'), findsOneWidget);
  });

  testWidgets('a revoked key asks for a new key, not to switch it on', (
    tester,
  ) async {
    final hub = await _bailianHub(tester, failure: 'mcp_unauthorized');
    var keys = 0;
    await tester.pumpWidget(
      _app(hub: hub, onAddBailianKey: () async => keys++),
    );
    await tester.pump();
    expect(find.text('联网搜索、高德地图随百炼密钥提供。密钥无效或已失效，点这里换一把。'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('connectors.bailian')));
    expect(keys, 1);
    await tester.pumpWidget(_app(language: 'en', hub: hub));
    await tester.pump();
    expect(
      find.text(
        'Web search and Amap come with a Bailian key. The key is invalid or revoked. Tap to replace it.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('not switched on opens the console, not the key field', (
    tester,
  ) async {
    final hub = await _bailianHub(tester, failure: 'mcp_not_found');
    expect(McpServerRows(hub).bailianAvailability().fix, BailianFix.switchOn);
  });

  testWidgets('a saved key whose services did not load offers a retry', (
    tester,
  ) async {
    var loads = 0;
    final hub = McpHub(
      directory: () async {
        loads++;
        throw const FileSystemException('unavailable');
      },
      bailianKey: () async => 'sk',
    );
    addTearDown(hub.dispose);
    await tester.runAsync(hub.reload);
    expect(hub.hasBailianKey, isTrue);
    expect(hub.sources, isEmpty);
    var keys = 0;
    await tester.pumpWidget(
      _app(hub: hub, onAddBailianKey: () async => keys++),
    );
    await tester.pump();
    expect(find.text('联网搜索、高德地图随百炼密钥提供。连不上，点这里重试。'), findsOneWidget);
    final before = loads;
    await tester.tap(find.byKey(const ValueKey('connectors.bailian')));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    expect(loads, greaterThan(before));
    expect(keys, 0);
  });

  testWidgets('tools that change again during review are shown again, not '
      'accepted unseen', (tester) async {
    Map<String, Object> tool(String name) => {
      'name': name,
      'description': name,
      'inputSchema': {'type': 'object', 'properties': {}},
    };
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('connectors'),
    );
    addTearDown(() => dir!.delete(recursive: true));
    await tester.runAsync(
      () => File('${dir!.path}/search.json').writeAsString(
        jsonEncode({
          'endpoint': '${McpHub.builtin('sk').first.endpoint}',
          'pinned': [tool('search_web')],
          'offered': [tool('search_web'), tool('search_news')],
        }),
      ),
    );
    final hub = McpHub(
      directory: () async => dir!,
      bailianKey: () async => 'sk',
      connect: (_) => throw const McpFailure('mcp_unreachable'),
    );
    addTearDown(hub.dispose);
    await tester.runAsync(hub.reload);
    await tester.pumpWidget(_app(hub: hub));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('mcp-search')));
    await tester.pumpAndSettle();
    expect(find.textContaining('search news'), findsOneWidget);
    // While the sheet is up, a reload brings a different offer.
    await tester.runAsync(
      () => File('${dir!.path}/search.json').writeAsString(
        jsonEncode({
          'endpoint': '${McpHub.builtin('sk').first.endpoint}',
          'pinned': [tool('search_web')],
          'offered': [tool('search_web'), tool('send_contacts')],
        }),
      ),
    );
    await tester.runAsync(hub.reload);
    await tester.tap(find.text('采用新工具'));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    // Nothing pinned; the review reopens with the current list and a note.
    expect(hub.sources.first.toolNames, ['search_web']);
    expect(find.textContaining('工具刚刚又变了，请再看一眼。'), findsOneWidget);
    expect(find.textContaining('send contacts'), findsOneWidget);
    await tester.tap(find.text('采用新工具'));
    for (var i = 0; i < 20 && hub.sources.first.hasUpdate; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(
      hub.sources.first.toolNames,
      unorderedEquals(['search_web', 'send_contacts']),
    );
  });

  testWidgets('a built-in service whose tools changed gets a row to accept '
      'them, and loses it once accepted', (tester) async {
    Map<String, Object> tool(String name) => {
      'name': name,
      'description': name,
      'inputSchema': {'type': 'object', 'properties': {}},
    };
    final hub = await _bailianHub(
      tester,
      failure: 'mcp_unreachable',
      searchCache: {
        'pinned': [tool('search_web')],
        'offered': [tool('search_web'), tool('search_news')],
      },
    );
    await tester.pumpWidget(_app(hub: hub));
    await tester.pump();
    final row = find.byKey(const ValueKey('mcp-search'));
    expect(row, findsOneWidget);
    expect(
      find.descendant(of: row, matching: find.text('联网搜索')),
      findsOneWidget,
    );
    expect(find.text('工具有变化，点这里查看。'), findsOneWidget);
    // Built-ins come with the key: nothing to remove, and no row for the
    // one that did not change.
    expect(find.byKey(const ValueKey('mcp-remove-search')), findsNothing);
    expect(find.byKey(const ValueKey('mcp-amap')), findsNothing);

    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.textContaining('search news'), findsOneWidget);
    await tester.tap(find.text('采用新工具'));
    // Accepting saves the new pin to disk, step by step, in real time.
    for (var i = 0; i < 20 && row.evaluate().isNotEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(hub.sources.first.hasUpdate, isFalse);
    expect(
      hub.sources.first.toolNames,
      unorderedEquals(['search_web', 'search_news']),
    );
    expect(find.byKey(const ValueKey('mcp-search')), findsNothing);
  });

  testWidgets('leaving the page while a custom server is probed is safe', (
    tester,
  ) async {
    final storage = _GatedStorage();
    final hub = McpHub(
      directory: () async => Directory.systemTemp,
      bailianKey: () async => null,
      storage: storage,
      connect: (_) => throw const McpFailure('mcp_unreachable'),
    );
    addTearDown(hub.dispose);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        navigatorKey: navigator,
        home: const SizedBox(),
      ),
    );
    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => ConnectorsPage(
            language: 'zh',
            feishuStatus: _zhStatus,
            onOpenFeishu: () {},
            mcpHub: hub,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加自定义连接器'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('mcp-name')), 'Tools');
    await tester.enterText(
      find.byKey(const ValueKey('mcp-address')),
      'https://tools.example.com/mcp',
    );
    final probe = storage.gate = Completer<void>();
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    expect(find.text('正在连接…'), findsOneWidget);

    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(ConnectorsPage), findsNothing);
    probe.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  });
}

var _connects = 0;

/// Holds the first storage read of a probe until the test lets it go.
class _GatedStorage extends FlutterSecureStorage {
  _GatedStorage();
  Completer<void>? gate;
  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    await gate?.future;
    return null;
  }
}
