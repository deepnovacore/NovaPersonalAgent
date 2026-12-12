import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../apple/alarm_book.dart';
import '../apple/apple_connector.dart';
import '../connectors/account_connector.dart';
import '../mcp/mcp_hub.dart';
import '../mcp/mcp_tool_source.dart';
import '../permissions/system_permissions.dart';
import '../photos/photo_insight.dart';
import '../location/location_connector.dart';
import '../weather/weather_connector.dart';
import 'account_connect.dart';
import 'alarm_views.dart';
import 'app_link_card.dart' show mapAppIcon;
import 'components.dart';
import 'connector_row.dart';
import 'map_apps.dart';
import 'mcp_page.dart';
import 'motion.dart';
import 'nova_notice.dart';
import 'theme.dart';

/// Projected state of the Feishu connector, resolved by the caller from the
/// `FeishuHost` so this page stays purely presentational and cheap to test.
/// [tone] warning means a sign-in has to be redone; [connect] that nothing is
/// set up yet and a tap connects it.
typedef FeishuConnectorStatus = ({String label, NovaTone tone, bool connect});

/// Where an OS-permission connector stands, as the user sees it.
/// `restricted` is parental controls or device management: nothing the user
/// can switch on, so it offers no action. `askLater` is a permission NearSide
/// asks for itself the first time it has a use for it.
enum ConnectorAccess {
  notRequested,
  connected,
  turnedOff,

  /// Allowed, but less than NearSide needs (Calendar: add events, no reading).
  /// Only Settings can raise it.
  limited,
  restricted,
  askLater,
}

/// One row of the "On this phone" section.
class ConnectorItem {
  const ConnectorItem({
    required this.id,
    required this.title,
    required this.icon,
    this.end,
    this.access,
    this.detail,
    this.onTap,
    this.disconnect,
    this.purpose,
    this.glance,
  });
  final String id, title;
  final Widget icon;
  final ConnectorEnd? end;
  final ConnectorAccess? access;

  /// Only rows that stand for a page rather than a connector (a paired
  /// computer's settings) say what they are for, and a row that is not in
  /// its plain state says why in a few words (limited, last try failed).
  final String? detail;
  final VoidCallback? onTap;

  /// A connected row whose tap offers to disconnect: the label of that
  /// choice and what it does.
  final ({String label, VoidCallback run})? disconnect;

  /// What it lets NearSide do for the user, in one line (the 我的 tab's
  /// 可连接 rows, and connected rows with no [glance]).
  final String? purpose;

  /// A look at what it holds once connected (the next event, photos read);
  /// null when there is nothing to show.
  final String? glance;

  /// Connected, or allowed but limited: the 我的 tab lists it under 已连接.
  bool get connected =>
      access == ConnectorAccess.connected || access == ConnectorAccess.limited;

  /// Not connected but one tap away (Connect, or an amber fix): listed
  /// under 可连接. Restricted and ask-later rows have nothing to tap.
  bool get connectable =>
      access == ConnectorAccess.notRequested ||
      access == ConnectorAccess.turnedOff;
}

/// What each connector is for, by id, in one line.
String? connectorPurpose(String id, String language) {
  final zh = language == 'zh';
  return switch (id) {
    'calendar' => zh ? '行程提醒、会议准备、时间规划' : 'Trips, meeting prep, planning',
    'photos' =>
      zh ? '识别照片内容，用于回顾与整理' : 'Recognizes photo content for review and sorting',
    'notifications' => zh ? '重要事项即时通知' : 'Immediate alerts for important items',
    'weather' => zh ? '出行前天气提醒' : 'Weather reminders before you head out',
    'location' =>
      zh
          ? '用于「附近」「我在哪」等位置查询'
          : 'For location questions such as “nearby” and “where am I”',
    'maps' => zh ? '查询路线与地点，估算出发时间' : 'Routes and places, and when to leave',
    'music' => zh ? '按场景播放音乐' : 'Plays music for the moment',
    'alarms' => zh ? '设置闹钟与计时器' : 'Sets alarms and timers',
    'feishu' => zh ? '读取消息并生成周报' : 'Reads chats and drafts weekly reports',
    'github' => zh ? '跟踪 PR 与 issue 的变更' : 'Tracks changes to PRs and issues',
    'notion' => zh ? '将整理后的内容存入笔记' : 'Saves organized content to your notes',
    'qqdocs' => zh ? '查找、阅读和创建在线文档' : 'Finds, reads and creates online docs',
    'didi' =>
      zh
          ? '查询打车价格，在滴滴中填好起终点'
          : 'Checks ride fares and fills in the trip in DiDi',
    _ => null,
  };
}

/// The Feishu row as a [ConnectorItem], for the 我的 tab.
ConnectorItem feishuConnectorItem(
  FeishuConnectorStatus status, {
  required String language,
  VoidCallback? onOpen,
}) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  final warning = status.tone == NovaTone.warning;
  return ConnectorItem(
    id: 'feishu',
    title: t('飞书', 'Feishu / Lark'),
    icon: AppIconTile.asset('assets/connectors/feishu.png'),
    access: warning
        ? ConnectorAccess.turnedOff
        : status.connect
        ? ConnectorAccess.notRequested
        : ConnectorAccess.connected,
    end: warning
        ? ConnectorFix(t('重新登录', 'Sign in again'), onOpen)
        : status.connect
        ? ConnectorConnect(onOpen)
        : ConnectorState(status.label),
    onTap: onOpen,
    purpose: connectorPurpose('feishu', language),
  );
}

/// Tencent Docs or DiDi as a [ConnectorItem], for the 我的 tab: connected
/// once its key is saved. [onConnect] opens the key form (also for a key
/// the service refused); [onOpen] the Connectors page, where the key is
/// changed or removed.
ConnectorItem keyedConnectorItem(
  McpHub hub,
  KeyedService service, {
  required String language,
  VoidCallback? onConnect,
  VoidCallback? onOpen,
}) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  final status = hub.sources
      .where((e) => e.server.builtin && e.server.id == service.id)
      .firstOrNull
      ?.status;
  final keyed = hub.hasKey(service);
  final refused = keyed && status == McpStatus.unauthorized;
  return ConnectorItem(
    id: service.id,
    title: keyedServiceName(service, language),
    icon: AppIconTile.appIcon('assets/connectors/${service.id}.png'),
    access: !keyed
        ? ConnectorAccess.notRequested
        : refused
        ? ConnectorAccess.turnedOff
        : ConnectorAccess.connected,
    end: !keyed
        ? ConnectorConnect(onConnect)
        : refused
        ? ConnectorFix(t('重新连接', 'Reconnect'), onConnect)
        : ConnectorState(t('已连接', 'Connected')),
    detail: !keyed || refused
        ? null
        : switch (status) {
            null ||
            McpStatus.notEnabled ||
            McpStatus.unreachable => t('无法连接', 'Unable to connect'),
            McpStatus.rateLimited => t('额度已用完', 'Out of quota'),
            _ => null,
          },
    onTap: onOpen,
    purpose: connectorPurpose(service.id, language),
  );
}

/// GitHub or Notion as a [ConnectorItem], for the 我的 tab.
ConnectorItem accountConnectorItem(
  AccountConnector connector, {
  required String language,
  required VoidCallback onConnect,
}) => ConnectorItem(
  id: connector.id,
  title: accountTitle(connector.id),
  icon: accountIcon(connector.id),
  access: switch (connector.state) {
    AccountState.on => ConnectorAccess.connected,
    AccountState.broken => ConnectorAccess.turnedOff,
    // Connecting: still on its way, the row keeps its Connect place.
    AccountState.off || AccountState.connecting => ConnectorAccess.notRequested,
  },
  end: accountEnd(connector, language, onConnect),
  purpose: connectorPurpose(connector.id, language),
);

/// The phone's own services NearSide can use. A permission this platform does
/// not manage has no row, except Photos and Weather where this phone runs
/// them ([photosSupported], [weather]): those rows are always there.
///
/// Nothing here asks for a permission until its Connect is tapped, and
/// notifications are asked for the first time NearSide has something to tell.
List<ConnectorItem> systemConnectorItems(
  PermissionCoordinator permissions, {
  required String language,
  VoidCallback? onOpenSettings,
  bool photosSupported = false,
  PhotoIndexer? photos,
  VoidCallback? onConnectPhotos,
  VoidCallback? onOpenPhotos,
  WeatherConnector? weather,
  String? nextCalendarEvent,
  VoidCallback? onConnectWeather,
  LocationConnector? location,
  VoidCallback? onConnectLocation,
  Map<AppleConnectorKind, AppleConnector> apple = const {},
  void Function(AppleConnectorKind)? onConnectApple,
  AlarmBook? alarms,
  VoidCallback? onOpenAlarms,
  DateTime? now,
}) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  final turnOn = t('去开启', 'Turn on');
  final connected = ConnectorState(t('已连接', 'Connected'));
  final restricted = ConnectorState(t('受限', 'Restricted'));

  ConnectorItem? calendar() {
    final status = permissions.status(SystemPermission.calendar);
    if (status == PermissionStatus.unavailable) return null;
    final access = _access(status);
    // The last Connect got no answer from iOS: say so, and Connect stays.
    final failed =
        access == ConnectorAccess.notRequested &&
        permissions.failed(SystemPermission.calendar);
    return ConnectorItem(
      id: SystemPermission.calendar.name,
      title: t('日历', 'Calendar'),
      icon: AppIconTile.calendar(now: now, language: language),
      access: access,
      purpose: connectorPurpose('calendar', language),
      glance: access == ConnectorAccess.connected && nextCalendarEvent != null
          ? t('下一个：$nextCalendarEvent', 'Next: $nextCalendarEvent')
          : null,
      detail: switch (access) {
        ConnectorAccess.limited => t('仅可添加日程', 'Can only add events'),
        _ when failed => t('连接失败，请重试', 'Could not connect. Try again'),
        _ => null,
      },
      end: switch (access) {
        ConnectorAccess.connected => connected,
        ConnectorAccess.turnedOff => ConnectorFix(turnOn, onOpenSettings),
        ConnectorAccess.limited => ConnectorFix(
          t('开启完整权限', 'Allow full access'),
          onOpenSettings,
        ),
        ConnectorAccess.restricted => restricted,
        _ => ConnectorConnect(
          () => unawaited(permissions.request(SystemPermission.calendar)),
        ),
      },
    );
  }

  ConnectorItem? photoRow() {
    if (!photosSupported && photos == null) return null;
    final status = permissions.status(SystemPermission.photos);
    if (!photosSupported && status == PermissionStatus.unavailable) {
      return null;
    }
    final on = photos != null && photos.index.enabled;
    final access = switch (status) {
      PermissionStatus.granted when on => ConnectorAccess.connected,
      PermissionStatus.denied => ConnectorAccess.turnedOff,
      PermissionStatus.restricted => ConnectorAccess.restricted,
      // Undecided, unknown yet, or allowed in iOS but off in NearSide.
      _ => ConnectorAccess.notRequested,
    };
    return ConnectorItem(
      id: SystemPermission.photos.name,
      title: t('相册', 'Photos'),
      icon: AppIconTile.photos(),
      access: access,
      purpose: connectorPurpose('photos', language),
      glance: access == ConnectorAccess.connected && photos!.seen > 0
          ? t(
              '已读 ${_count(photos.seen)} 张 · 本机识别',
              '${_count(photos.seen)} photos read · on this phone',
            )
          : null,
      end: switch (access) {
        ConnectorAccess.connected => ConnectorState(
          photoStatusText(photos!, language),
        ),
        ConnectorAccess.turnedOff => ConnectorFix(turnOn, onOpenSettings),
        ConnectorAccess.restricted => restricted,
        _ => ConnectorConnect(onConnectPhotos),
      },
      onTap: access == ConnectorAccess.connected ? onOpenPhotos : null,
    );
  }

  ConnectorItem? notifications() {
    final status = permissions.status(SystemPermission.notifications);
    if (status == PermissionStatus.unavailable) return null;
    final access = status == PermissionStatus.notDetermined
        ? ConnectorAccess.askLater
        : _access(status);
    return ConnectorItem(
      id: SystemPermission.notifications.name,
      title: t('通知', 'Notifications'),
      icon: AppIconTile.notifications(),
      access: access,
      purpose: connectorPurpose('notifications', language),
      end: switch (access) {
        ConnectorAccess.connected => connected,
        ConnectorAccess.turnedOff => ConnectorFix(turnOn, onOpenSettings),
        ConnectorAccess.restricted => restricted,
        _ => ConnectorState(t('需要时询问', 'Asked when needed')),
      },
    );
  }

  ConnectorItem? weatherRow() {
    if (weather == null) return null;
    final access = !weather.wanted
        ? ConnectorAccess.notRequested
        : switch (weather.location) {
            PermissionStatus.denied => ConnectorAccess.turnedOff,
            PermissionStatus.restricted => ConnectorAccess.restricted,
            PermissionStatus.granted => ConnectorAccess.connected,
            // Undecided, or unknown: Connect asks (or reads) again.
            _ => ConnectorAccess.notRequested,
          };
    return ConnectorItem(
      id: 'weather',
      title: t('天气', 'Weather'),
      icon: AppIconTile.weather(),
      access: access,
      purpose: connectorPurpose('weather', language),
      end: switch (access) {
        ConnectorAccess.connected => connected,
        ConnectorAccess.turnedOff => ConnectorFix(turnOn, onOpenSettings),
        ConnectorAccess.restricted => restricted,
        _ => ConnectorConnect(onConnectWeather),
      },
      // Whatever iOS says, a Weather the user chose can be switched off.
      disconnect: !weather.wanted
          ? null
          : (
              label: t('断开天气', 'Disconnect Weather'),
              run: () => unawaited(weather.disconnect()),
            ),
    );
  }

  // Location shares Weather's permission: each has its own Connect.
  ConnectorItem? locationRow() {
    if (location == null) return null;
    final access = !location.wanted
        ? ConnectorAccess.notRequested
        : switch (location.location) {
            PermissionStatus.denied => ConnectorAccess.turnedOff,
            PermissionStatus.restricted => ConnectorAccess.restricted,
            PermissionStatus.granted => ConnectorAccess.connected,
            _ => ConnectorAccess.notRequested,
          };
    return ConnectorItem(
      id: 'location',
      title: t('定位', 'Location'),
      icon: AppIconTile.location(),
      access: access,
      purpose: connectorPurpose('location', language),
      end: switch (access) {
        ConnectorAccess.connected => connected,
        ConnectorAccess.turnedOff => ConnectorFix(turnOn, onOpenSettings),
        ConnectorAccess.restricted => restricted,
        _ => ConnectorConnect(onConnectLocation),
      },
      disconnect: !location.wanted
          ? null
          : (
              label: t('断开定位', 'Disconnect Location'),
              run: () => unawaited(location.disconnect()),
            ),
    );
  }

  // Maps, Music and Alarms (iOS standalone). Alarms need iOS 26: below it
  // there is no row at all, so there is no switch to turn on.
  ConnectorItem? appleRow(AppleConnectorKind kind) {
    final connector = apple[kind];
    if (connector == null || !connector.supported) return null;
    final access = !connector.wanted
        ? ConnectorAccess.notRequested
        : switch (connector.permission) {
            PermissionStatus.denied => ConnectorAccess.turnedOff,
            PermissionStatus.restricted => ConnectorAccess.restricted,
            PermissionStatus.granted => ConnectorAccess.connected,
            _ => ConnectorAccess.notRequested,
          };
    final name = switch (kind) {
      AppleConnectorKind.maps => t('地图', 'Maps'),
      AppleConnectorKind.music => t('音乐', 'Music'),
      AppleConnectorKind.alarms => t('闹钟', 'Alarms'),
    };
    final opensAlarms =
        kind == AppleConnectorKind.alarms &&
        access == ConnectorAccess.connected &&
        alarms != null &&
        onOpenAlarms != null;
    return ConnectorItem(
      id: kind.name,
      title: name,
      icon: switch (kind) {
        AppleConnectorKind.maps => AppIconTile.maps(),
        AppleConnectorKind.music => AppIconTile.music(),
        AppleConnectorKind.alarms => AppIconTile.alarms(),
      },
      access: access,
      purpose: connectorPurpose(kind.name, language),
      glance: opensAlarms ? alarmsGlance(alarms, language) : null,
      detail: opensAlarms ? alarmsGlance(alarms, language) : null,
      // A connected Alarms row opens the alarms, with a chevron in place of
      // 已连接; disconnect is on that page.
      onTap: opensAlarms ? onOpenAlarms : null,
      end: switch (access) {
        ConnectorAccess.connected when opensAlarms => null,
        ConnectorAccess.connected => connected,
        ConnectorAccess.turnedOff => ConnectorFix(turnOn, onOpenSettings),
        ConnectorAccess.restricted => restricted,
        _ => ConnectorConnect(
          onConnectApple == null ? null : () => onConnectApple(kind),
        ),
      },
      disconnect: !connector.wanted
          ? null
          : (
              label: t('断开$name', 'Disconnect $name'),
              run: () => unawaited(connector.disconnect()),
            ),
    );
  }

  return [
    ?calendar(),
    ?photoRow(),
    ?notifications(),
    ?weatherRow(),
    ?locationRow(),
    for (final kind in AppleConnectorKind.values) ?appleRow(kind),
  ];
}

ConnectorAccess _access(PermissionStatus status) => switch (status) {
  PermissionStatus.granted => ConnectorAccess.connected,
  PermissionStatus.notDetermined => ConnectorAccess.notRequested,
  PermissionStatus.restricted => ConnectorAccess.restricted,
  PermissionStatus.writeOnly => ConnectorAccess.limited,
  _ => ConnectorAccess.turnedOff,
};

/// How far photo tagging got, for the Photos row: 「640 / 1,820」, and
/// 「部分照片」 when only some photos are allowed.
String photoStatusText(PhotoIndexer photos, String language) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  final limited = photos.access == PhotoAccess.limited;
  if (photos.total == 0) {
    return limited ? t('部分照片', 'Some photos') : t('已连接', 'Connected');
  }
  final progress = photos.seen >= photos.total
      ? t('已连接', 'Connected')
      : '${_count(photos.seen)} / ${_count(photos.total)}';
  return limited ? '${t('部分照片', 'Some photos')} · $progress' : progress;
}

String _count(int value) => value.toString().replaceAllMapped(
  RegExp(r'\B(?=(\d{3})+(?!\d))'),
  (_) => ',',
);

/// Everything NearSide can reach beyond the chat: the phone's own services and
/// outside ones. One page, opened from Settings and from the drawer. Each row
/// is an icon, a name and one of three ends: a grey state, a blue Connect or
/// an amber fix.
class ConnectorsPage extends StatefulWidget {
  const ConnectorsPage({
    super.key,
    required this.language,
    required this.feishuStatus,
    required this.onOpenFeishu,
    this.systemServices = const [],
    this.mcpHub,
    this.onAddBailianKey,
    this.accounts = const [],
    this.onConnectAccount,
  });
  final String language;
  final FeishuConnectorStatus feishuStatus;
  final VoidCallback? onOpenFeishu;
  final List<ConnectorItem> systemServices;

  /// Web search, Amap and custom MCP servers; absent where this phone does
  /// not run them (a paired computer does).
  final McpHub? mcpHub;

  /// Opens the Bailian key field. The hub is reloaded by the caller after.
  final Future<void> Function()? onAddBailianKey;

  /// GitHub, Notion: services reached with the user's own account.
  final List<AccountConnector> accounts;
  final void Function(AccountConnector)? onConnectAccount;

  @override
  State<ConnectorsPage> createState() => _ConnectorsPageState();
}

class _ConnectorsPageState extends State<ConnectorsPage>
    with WidgetsBindingObserver {
  McpServerRows? _mcp;

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _syncMcp();
    // An app installed or removed since the last look shows in the choice.
    if (DefaultMap.supported) unawaited(DefaultMap.refresh());
  }

  @override
  void didUpdateWidget(ConnectorsPage old) {
    super.didUpdateWidget(old);
    if (old.mcpHub != widget.mcpHub || old.language != widget.language) {
      _syncMcp();
    }
  }

  void _syncMcp() {
    _mcp?.dispose();
    final hub = widget.mcpHub;
    _mcp = hub == null ? null : McpServerRows(hub, language: widget.language);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _mcp?.dispose();
    super.dispose();
  }

  /// Back from the Bailian console (or anywhere): what was switched on there
  /// shows without a manual retry.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final hub = widget.mcpHub;
    if (state == AppLifecycleState.resumed &&
        hub != null &&
        hub.sources.any((s) => s.status != McpStatus.ready)) {
      unawaited(hub.reload());
    }
  }

  Future<void> _offerDisconnect(({String label, VoidCallback run}) d) async {
    final choice = await showNovaActions(
      context,
      language: widget.language,
      actions: [(value: 'disconnect', label: d.label, destructive: true)],
    );
    if (choice == 'disconnect') d.run();
  }

  Widget _system(ConnectorItem item) => ConnectorRow(
    id: item.id,
    icon: item.icon,
    title: item.title,
    language: widget.language,
    end: item.end,
    subtitle: item.detail,
    chevron: item.end == null && item.onTap != null,
    onTap:
        item.onTap ??
        switch (item.disconnect) {
          final d? => () => unawaited(_offerDisconnect(d)),
          null => null,
        },
  );

  Widget _feishu() {
    final status = widget.feishuStatus;
    return ConnectorRow(
      id: 'feishu',
      icon: AppIconTile.asset('assets/connectors/feishu.png'),
      title: t('飞书', 'Feishu / Lark'),
      language: widget.language,
      end: switch (status.tone) {
        NovaTone.warning => ConnectorFix(
          t('重新登录', 'Sign in again'),
          widget.onOpenFeishu,
        ),
        _ when status.connect => ConnectorConnect(widget.onOpenFeishu),
        _ => ConnectorState(status.label),
      },
      onTap: widget.onOpenFeishu,
    );
  }

  Widget _account(AccountConnector connector) {
    void connect() => widget.onConnectAccount?.call(connector);
    final title = accountTitle(connector.id);
    final signedIn =
        connector.state == AccountState.on ||
        connector.state == AccountState.broken;
    return ConnectorRow(
      id: connector.id,
      icon: accountIcon(connector.id),
      title: title,
      language: widget.language,
      end: accountEnd(connector, widget.language, connect),
      onTap: signedIn
          ? () => unawaited(
              _offerDisconnect((
                label: t('断开 $title', 'Disconnect $title'),
                run: () => unawaited(connector.disconnect()),
              )),
            )
          : null,
    );
  }

  /// The map app navigation cards open: only the installed ones are offered.
  Widget _defaultMap() {
    final app = DefaultMap.effective;
    return ConnectorRow(
      id: 'default-map',
      icon: mapAppIcon(app),
      title: t('默认地图', 'Default map'),
      language: widget.language,
      end: ConnectorState(mapAppName(app, widget.language)),
      onTap: () => unawaited(_chooseMap()),
    );
  }

  Future<void> _chooseMap() async {
    await DefaultMap.refresh();
    if (!mounted) return;
    final current = DefaultMap.effective;
    final selected = await showNovaSheet<MapApp>(
      context,
      useSafeArea: false,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 16),
            NovaSection(
              surface: Nova.sheetCell,
              footer: t(
                '点按导航卡片将打开此 App；若已卸载，使用 Apple 地图。',
                'Navigation cards open this app. If it is removed, Apple Maps opens instead.',
              ),
              children: [
                for (final app in MapApp.values)
                  if (DefaultMap.installed.value.contains(app))
                    NovaTile(
                      key: ValueKey('default-map.${app.name}'),
                      surface: Nova.sheetCell,
                      leading: mapAppIcon(app),
                      title: mapAppName(app, widget.language),
                      trailing: app == current
                          ? Icon(
                              LucideIcons.check,
                              size: 18,
                              color: Nova.accent,
                            )
                          : null,
                      onTap: () => Navigator.pop(context, app),
                    ),
              ],
            ),
          ],
        ),
      ),
    );
    if (selected == null || selected == current) return;
    try {
      await DefaultMap.choose(selected);
    } catch (_) {
      if (!mounted) return;
      NovaFloatingNotice.show(
        context,
        title: t(
          '没能保存默认地图，请重试。',
          'Could not save the default map. Please retry.',
        ),
        tone: NovaNoticeTone.error,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final mcp = _mcp;
    return NovaPage(
      title: t('连接器', 'Connectors'),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: Listenable.merge([
            widget.mcpHub,
            mcp?.adding,
            DefaultMap.chosen,
            DefaultMap.installed,
            ...widget.accounts,
          ]),
          builder: (context, _) => ListView(
            padding: const EdgeInsets.only(top: 8, bottom: 32),
            children: [
              if (widget.systemServices.isNotEmpty)
                NovaSection(
                  header: t('手机上的', 'On this phone'),
                  children: [
                    for (final item in widget.systemServices) _system(item),
                  ],
                ),
              if (DefaultMap.supported)
                NovaSection(
                  header: t('导航', 'Navigation'),
                  children: [_defaultMap()],
                ),
              NovaSection(
                header: t('服务', 'Services'),
                children: [
                  if (mcp != null) ...[
                    mcp.searchRow(context),
                    mcp.amapRow(context, onAddKey: widget.onAddBailianKey),
                    for (final service in KeyedService.values)
                      mcp.keyedRow(context, service),
                  ],
                  _feishu(),
                  for (final account in widget.accounts) _account(account),
                  if (mcp != null) ...[
                    for (final source in mcp.custom) mcp.tile(context, source),
                    ConnectorRow(
                      id: 'mcp-add',
                      icon: AppIconTile.mcp(),
                      title: mcp.adding.value
                          ? t('正在连接…', 'Connecting…')
                          : t('添加 MCP 服务', 'Add an MCP server'),
                      language: widget.language,
                      chevron: true,
                      onTap: mcp.canAdd ? () => mcp.add(context) : null,
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
