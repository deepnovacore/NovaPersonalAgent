import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../mcp/mcp_hub.dart';
import '../mcp/mcp_tool_source.dart';
import '../permissions/system_permissions.dart';
import '../photos/photo_insight.dart';
import 'components.dart';
import 'mcp_page.dart';
import 'theme.dart';

/// Projected state of the Feishu connector, resolved by the caller from the
/// `FeishuHost` so this page stays purely presentational and cheap to test.
typedef FeishuConnectorStatus = ({
  String label,
  String subtitle,
  NovaTone tone,
});

/// Where an OS-permission connector stands, as the user sees it.
/// `restricted` is parental controls or device management: nothing the user
/// can switch on, so it offers no action.
enum ConnectorAccess { notRequested, connected, turnedOff, restricted }

/// One row of the Connectors page. A row with [access] shows the permission
/// controls; without it, [detail] and an optional [onTap] make a plain row.
class ConnectorItem {
  const ConnectorItem({
    required this.id,
    required this.title,
    required this.icon,
    this.detail,
    this.access,
    this.note,
    this.onConnect,
    this.onTurnOn,
    this.onTap,
  });
  final String id, title;
  final IconData icon;
  final String? detail;

  /// Names the part that is off or restricted when only one of a row's
  /// permissions is (calendar and reminders share one row).
  final String? note;
  final ConnectorAccess? access;
  final VoidCallback? onConnect, onTurnOn, onTap;
}

/// The phone's own services that Nova can use right now. A permission this
/// platform does not manage has no row: what does not work does not appear.
///
/// [photos] is the photo tagger where this phone runs one; once connected its
/// row shows how far tagging got and opens [onOpenPhotos].
List<ConnectorItem> systemConnectorItems(
  PermissionCoordinator permissions, {
  required String language,
  VoidCallback? onOpenSettings,
  PhotoIndexer? photos,
  VoidCallback? onOpenPhotos,
}) {
  final photosOff = photos != null && !photos.index.enabled;
  String t(String zh, String en) => language == 'zh' ? zh : en;
  final rows = [
    (
      permission: SystemPermission.calendar,
      title: t('日历与提醒事项', 'Calendar & reminders'),
      icon: LucideIcons.calendar,
      detail: t(
        '你问到日程或提醒时读取，改动前先问你。',
        'Read when you ask about your schedule. Nova asks before changing it.',
      ),
    ),
    if (photos != null)
      (
        permission: SystemPermission.photos,
        title: t('相册', 'Photos'),
        icon: LucideIcons.image,
        detail: t(
          '在这台手机上给照片打标签，照片不上传。',
          'Tags your photos on this phone. Photos are never uploaded.',
        ),
      ),
    (
      permission: SystemPermission.notifications,
      title: t('通知', 'Notifications'),
      icon: LucideIcons.bell,
      detail: t(
        '定时任务完成或需要你确认时告诉你。',
        'Hear back when a scheduled task finishes or needs you.',
      ),
    ),
  ];
  String partName(PermissionPart part) => switch (part) {
    PermissionPart.calendar => t('日历', 'Calendar'),
    PermissionPart.reminders => t('提醒事项', 'Reminders'),
    PermissionPart.notifications => t('通知', 'Notifications'),
    PermissionPart.photos => t('相册', 'Photos'),
  };
  // The single part of a shared row that is in [status] while the rest are not.
  PermissionPart? alone(SystemPermission permission, PermissionStatus status) {
    final matching = [
      for (final part in permission.parts)
        if (permissions.part(part) == status) part,
    ];
    return permission.parts.length > 1 && matching.length == 1
        ? matching.single
        : null;
  }

  return [
    for (final row in rows)
      if (permissions.status(row.permission) case final status
          when status != PermissionStatus.unavailable)
        if (row.permission == SystemPermission.photos &&
            status == PermissionStatus.granted &&
            photosOff)
          // Allowed in iOS, disconnected in Nova: connecting again is a tap.
          ConnectorItem(
            id: row.permission.name,
            title: row.title,
            icon: row.icon,
            detail: row.detail,
            access: ConnectorAccess.notRequested,
            onConnect: () => unawaited(photos.enable()),
          )
        else if (row.permission == SystemPermission.photos &&
            status == PermissionStatus.granted &&
            photos != null)
          ConnectorItem(
            id: row.permission.name,
            title: row.title,
            icon: row.icon,
            detail: photoProgressText(photos, language),
            onTap: onOpenPhotos,
          )
        else
          ConnectorItem(
            id: row.permission.name,
            title: row.title,
            icon: row.icon,
            detail: row.detail,
            access: switch (status) {
              PermissionStatus.granted => ConnectorAccess.connected,
              PermissionStatus.notDetermined => ConnectorAccess.notRequested,
              PermissionStatus.restricted => ConnectorAccess.restricted,
              _ => ConnectorAccess.turnedOff,
            },
            note: switch ((status, alone(row.permission, status))) {
              (PermissionStatus.denied, final PermissionPart part) => t(
                '${partName(part)}已在系统设置里关闭',
                '${partName(part)} turned off in system Settings',
              ),
              (PermissionStatus.restricted, final PermissionPart part) => t(
                '${partName(part)}受系统限制，无法开启',
                '${partName(part)} restricted on this device',
              ),
              _ => null,
            },
            onConnect: () => unawaited(() async {
              await permissions.request(row.permission);
              // The first answer may come with access already: start at once.
              if (row.permission == SystemPermission.photos) {
                await photos?.enable();
              }
            }()),
            onTurnOn: onOpenSettings,
          ),
  ];
}

/// How far photo tagging got, for the Connectors row: 「已看 640 / 1,820 张 ·
/// 照片不上传」, and the scope when only some photos are allowed.
String photoProgressText(PhotoIndexer photos, String language) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  final limited = photos.access == PhotoAccess.limited;
  final progress = photos.total == 0
      ? (limited ? t('仅部分照片', 'Selected photos only') : t('已连接', 'Connected'))
      : t(
          '${limited ? '仅部分照片 · ' : ''}已看 ${_count(photos.seen)} / ${_count(photos.total)} 张',
          '${limited ? 'Selected only · ' : ''}${_count(photos.seen)} of ${_count(photos.total)} seen',
        );
  return '$progress · ${t('照片不上传', 'never uploaded')}';
}

String _count(int value) => value.toString().replaceAllMapped(
  RegExp(r'\B(?=(\d{3})+(?!\d))'),
  (_) => ',',
);

/// Everything Nova can reach beyond the chat: the phone's own services and
/// outside ones. One page, opened from Settings and from the drawer.
class ConnectorsPage extends StatefulWidget {
  const ConnectorsPage({
    super.key,
    required this.language,
    required this.feishuStatus,
    required this.onOpenFeishu,
    this.systemServices = const [],
    this.mcpHub,
    this.onAddBailianKey,
  });
  final String language;
  final FeishuConnectorStatus feishuStatus;
  final VoidCallback? onOpenFeishu;
  final List<ConnectorItem> systemServices;

  /// Custom MCP servers and the Bailian lookups; absent where this phone does
  /// not run them (a paired computer does).
  final McpHub? mcpHub;

  /// Opens the Bailian key field. The hub is reloaded by the caller after.
  final Future<void> Function()? onAddBailianKey;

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

  Widget _action(String key, String label, VoidCallback? onPressed) =>
      CupertinoButton(
        key: ValueKey(key),
        padding: const EdgeInsets.symmetric(horizontal: 4),
        minimumSize: const Size(44, 44),
        onPressed: onPressed,
        child: Text(label, style: TextStyle(color: Nova.accent, fontSize: 15)),
      );

  Widget _system(ConnectorItem item) {
    final (subtitle, color, trailing) = switch (item.access) {
      ConnectorAccess.notRequested => (
        item.detail,
        null,
        _action(
          'connector.connect.${item.id}',
          t('连接', 'Connect'),
          item.onConnect,
        ),
      ),
      ConnectorAccess.connected => (t('已连接', 'Connected'), Nova.ok, null),
      ConnectorAccess.turnedOff => (
        item.note ?? t('已在系统设置里关闭', 'Turned off in system Settings'),
        Nova.amber,
        _action(
          'connector.turn_on.${item.id}',
          t('去开启', 'Turn on'),
          item.onTurnOn,
        ),
      ),
      ConnectorAccess.restricted => (
        item.note ?? t('受系统限制，无法开启', 'Restricted on this device'),
        null,
        null,
      ),
      null => (
        item.detail,
        null,
        item.onTap == null ? null : const CupertinoListTileChevron(),
      ),
    };
    return NovaTile(
      key: ValueKey('connector.${item.id}'),
      leading: NovaIconTile(item.icon),
      title: item.title,
      titleLines: 1,
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: color == null ? null : TextStyle(color: color),
            ),
      trailing: trailing,
      onTap: item.access == null ? item.onTap : null,
    );
  }

  bool get _isZh => widget.language.toLowerCase().startsWith('zh');

  Widget _feishu() => NovaTile(
    key: const ValueKey('connector.feishu'),
    leading: const ConnectorLogo('assets/connectors/feishu.png'),
    title: t('飞书', 'Feishu / Lark'),
    subtitle: Text(widget.feishuStatus.subtitle),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        NovaStatusChip(
          widget.feishuStatus.label,
          tone: widget.feishuStatus.tone,
        ),
        const SizedBox(width: 6),
        const CupertinoListTileChevron(),
      ],
    ),
    onTap: widget.onOpenFeishu,
  );

  Widget _bailianFooter(McpServerRows mcp) {
    final availability = mcp.bailianAvailability();
    final text = !_isZh && !mcp.hub.hasBailianKey
        ? 'Built-in web search works without a key. Optional Bailian services (Amap) can be enabled by tapping here to add a Bailian key.'
        : '${t('联网搜索、高德地图随百炼密钥提供。', 'Web search and Amap come with a Bailian key.')}'
              '${t('', ' ')}${availability.text}';
    return GestureDetector(
      key: const ValueKey('connectors.bailian'),
      behavior: HitTestBehavior.opaque,
      onTap: switch (availability.fix) {
        BailianFix.addKey || BailianFix.replaceKey => widget.onAddBailianKey,
        BailianFix.switchOn => () => unawaited(mcp.openBailianConsole()),
        BailianFix.retry => () => unawaited(mcp.hub.reload()),
        null => null,
      },
      child: Padding(
        padding: const EdgeInsets.fromLTRB(32, 4, 32, 0),
        child: Text(
          text,
          style: TextStyle(color: Nova.secondary, fontSize: 13, height: 1.4),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mcp = _mcp;
    return NovaPage(
      title: t('连接器', 'Connectors'),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: Listenable.merge([widget.mcpHub, mcp?.adding]),
          builder: (context, _) {
            final mcpRows = mcp == null
                ? const <Widget>[]
                : [
                    for (final source in mcp.builtinUpdates)
                      mcp.tile(context, source),
                    for (final source in mcp.custom) mcp.tile(context, source),
                    NovaTile(
                      key: const ValueKey('mcp-add'),
                      leading: const NovaIconTile(LucideIcons.plus),
                      title: mcp.adding.value
                          ? t('正在连接…', 'Connecting…')
                          : t('添加自定义连接器', 'Add a custom connector'),
                      titleLines: 1,
                      onTap: mcp.canAdd ? () => mcp.add(context) : null,
                    ),
                  ];
            final externalChildren = _isZh
                ? [_feishu(), ...mcpRows]
                : [...mcpRows, _feishu()];
            return ListView(
              padding: const EdgeInsets.only(top: 8, bottom: 32),
              children: [
                if (widget.systemServices.isNotEmpty)
                  NovaSection(
                    header: t('系统服务', 'System services'),
                    children: [
                      for (final item in widget.systemServices) _system(item),
                    ],
                  ),
                NovaSection(
                  header: t('外部服务', 'External services'),
                  children: externalChildren,
                ),
                if (mcp != null) _bailianFooter(mcp),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// A service's own logo in the icon-tile slot. The tile stays white in both
/// palettes, the ground these marks are drawn for.
class ConnectorLogo extends StatelessWidget {
  const ConnectorLogo(this.asset, {super.key});
  final String asset;
  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(NovaRadius.control),
    child: ColoredBox(
      color: CupertinoColors.white,
      child: ExcludeSemantics(
        child: Image.asset(
          asset,
          width: 30,
          height: 30,
          filterQuality: FilterQuality.medium,
        ),
      ),
    ),
  );
}
