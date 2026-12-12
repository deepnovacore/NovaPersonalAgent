import 'package:flutter/cupertino.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'components.dart';
import 'connector_row.dart';
import 'connectors_page.dart' show ConnectorItem;
import 'motion.dart';
import 'profile/knowledge_card.dart';
import 'theme.dart';
import '../persona/persona.dart' show defaultAssistantName, named;

/// The desktop the 我的 tab's device card shows, already decided: which one
/// (the most recently seen), and whether the hub heard from it lately.
@immutable
class MyDeviceStatus {
  const MyDeviceStatus({
    required String this.name,
    required this.online,
    this.lastSeen,
  });

  /// No computer in the Space yet.
  const MyDeviceStatus.none() : name = null, online = false, lastSeen = null;

  /// Null when there is no computer.
  final String? name;
  final bool online;

  /// When it last reached the hub, local time; null when unknown.
  final DateTime? lastSeen;
}

/// The 「我的」 tab (board mobile-ia-1205 ③): the computer, what the
/// assistant knows about the user, the apps it can reach, then News and the
/// experience code. The assistant itself (persona, memory, diary) lives on
/// its own page, settings in the header.
class MyOverview extends StatelessWidget {
  const MyOverview({
    super.key,
    required this.onOpen,
    this.language = 'zh',
    this.assistantName = defaultAssistantName,
    this.device,
    this.onDevices,
    this.onConnectComputer,
    this.knowledge,
    this.connectors = const [],
    this.onConnectors,
    this.onExperienceCode,
    this.experienceActive = false,
    this.experienceDaysLeft,
    this.experiencePaused = false,
  });

  /// Opens a workspace page by number: 1 is News, 5 the profile.
  final void Function(int) onOpen;
  final String language;
  final String assistantName;

  /// The device card; null hides it (nothing to pair on this device).
  final MyDeviceStatus? device;

  /// 「全部 ›」 and a tap on a paired computer: the devices page.
  final VoidCallback? onDevices;

  /// 「连接电脑」 when there is none; [onDevices] by default.
  final VoidCallback? onConnectComputer;

  /// Usually a [KnowledgeCard]; an empty one by default.
  final Widget? knowledge;

  /// Every connector this phone can show, connected or not: connected ones
  /// list under 已连接, the ones a tap connects under 可连接.
  final List<ConnectorItem> connectors;

  /// 「管理 ›」 and a tap on a connected row: the Connectors page.
  final VoidCallback? onConnectors;
  final VoidCallback? onExperienceCode;

  /// A redeemed code, and how many days it has left when known.
  final bool experienceActive;
  final int? experienceDaysLeft;

  /// Redeemed but paused on this phone (模型服务 › 停用体验模型).
  final bool experiencePaused;

  String t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) {
    // Connected ones with something to show (a glance) lead.
    final allConnected = [
      for (final item in connectors)
        if (item.connected && item.glance != null) item,
      for (final item in connectors)
        if (item.connected && item.glance == null) item,
    ];
    final connectable = [
      for (final item in connectors)
        if (item.connectable) item,
    ];
    // Of each group only the first few show, and the Connectors page holds
    // every one (board 1211-A ⑥, board 1212 ④). Without the page to go to,
    // every one stays here.
    final connected = onConnectors == null
        ? allConnected
        : allConnected.take(shownPerGroup).toList();
    final available = onConnectors == null
        ? connectable
        : connectable.take(shownPerGroup).toList();
    final more = onConnectors == null
        ? 0
        : connectors.length - connected.length - available.length;
    return ListView(
      padding: EdgeInsets.fromLTRB(
        16,
        6 + MediaQuery.paddingOf(context).top,
        16,
        28 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        if (device case final device?) ...[
          _header(
            t('我的设备', 'My devices'),
            key: const ValueKey('my-overview.devices'),
            action: onDevices == null ? null : t('全部', 'All'),
            onAction: onDevices,
          ),
          MyDeviceCard(
            status: device,
            language: language,
            assistantName: assistantName,
            onTap: onDevices,
            onConnect: onConnectComputer ?? onDevices,
          ),
          const SizedBox(height: 18),
        ],
        knowledge ?? KnowledgeCard(language: language, onOpen: () => onOpen(5)),
        if (connected.isNotEmpty) ...[
          const SizedBox(height: 8),
          _header(
            t('已连接', 'Connected'),
            key: const ValueKey('my-overview.connected'),
            action: onConnectors == null ? null : t('管理', 'Manage'),
            onAction: onConnectors,
          ),
          _section([
            for (final item in connected)
              ConnectorRow(
                id: item.id,
                icon: item.icon,
                title: item.title,
                language: language,
                subtitle: item.detail ?? item.glance ?? item.purpose,
                chevron: true,
                onTap: item.onTap ?? onConnectors,
              ),
            // Nothing left to connect: the way to every connector closes
            // this group.
            if (available.isEmpty && more > 0)
              _allConnectors(connectors.length),
          ]),
        ],
        if (available.isNotEmpty || (connected.isEmpty && more > 0)) ...[
          const SizedBox(height: 8),
          if (available.isNotEmpty)
            _header(
              t('可连接', 'Available'),
              key: const ValueKey('my-overview.available'),
            ),
          _section([
            for (final item in available)
              ConnectorRow(
                id: item.id,
                icon: item.icon,
                title: item.title,
                language: language,
                subtitle: item.detail ?? item.purpose,
                end: item.end,
              ),
            if (more > 0) _allConnectors(connectors.length),
          ]),
        ],
        const SizedBox(height: 18),
        // Same rule as Settings: before a code is redeemed it is the way in
        // and leads; once redeemed it goes last.
        _section([
          if (!experienceActive) ...[
            if (onExperienceCode != null)
              NovaTile(
                key: const ValueKey('my-overview.experience'),
                leading: const NovaIconTile(LucideIcons.ticket),
                title: t('体验码', 'Experience code'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (experienceActive && experiencePaused)
                      Text(
                        t('已停用', 'Paused'),
                        style: TextStyle(color: Nova.tertiary, fontSize: 15),
                      )
                    else if (experienceActive)
                      Text(switch (experienceDaysLeft) {
                        final n? => t('已开通 · 剩 $n 天', 'Active · $n days left'),
                        null => t('已开通', 'Active'),
                      }, style: TextStyle(color: Nova.ok, fontSize: 15)),
                    const CupertinoListTileChevron(),
                  ],
                ),
                onTap: onExperienceCode,
              ),
          ],
          NovaTile(
            key: const ValueKey('my-overview.news'),
            leading: const NovaIconTile(LucideIcons.newspaper),
            title: t('资讯', 'News'),
            trailing: const CupertinoListTileChevron(),
            onTap: () => onOpen(1),
          ),
          if (experienceActive) ...[
            if (onExperienceCode != null)
              NovaTile(
                key: const ValueKey('my-overview.experience'),
                leading: const NovaIconTile(LucideIcons.ticket),
                title: t('体验码', 'Experience code'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (experienceActive && experiencePaused)
                      Text(
                        t('已停用', 'Paused'),
                        style: TextStyle(color: Nova.tertiary, fontSize: 15),
                      )
                    else if (experienceActive)
                      Text(switch (experienceDaysLeft) {
                        final n? => t('已开通 · 剩 $n 天', 'Active · $n days left'),
                        null => t('已开通', 'Active'),
                      }, style: TextStyle(color: Nova.ok, fontSize: 15)),
                    const CupertinoListTileChevron(),
                  ],
                ),
                onTap: onExperienceCode,
              ),
          ],
        ]),
      ],
    );
  }

  /// How many rows of 已连接 and of 可连接 show before 「查看全部」.
  static const shownPerGroup = 3;

  /// The last row of the last group: every connector, on the Connectors page.
  Widget _allConnectors(int count) => CupertinoButton(
    key: const ValueKey('my-overview.all-connectors'),
    minimumSize: const Size(0, 44),
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
    onPressed: onConnectors,
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Flexible(
          child: Text(
            t('查看全部 $count 个连接器', 'See all $count connectors'),
            style: TextStyle(
              color: Nova.accent,
              fontSize: 15,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        const SizedBox(width: 2),
        Icon(LucideIcons.chevronRight, size: 16, color: Nova.accent),
      ],
    ),
  );

  Widget _section(List<Widget> children) =>
      NovaSection(margin: EdgeInsets.zero, children: children);

  /// A group's title, with a caption beside it or an action (「全部 ›」) at
  /// the far end.
  Widget _header(
    String title, {
    Key? key,
    String? caption,
    String? action,
    VoidCallback? onAction,
  }) => Padding(
    key: key,
    // An action takes 44 pt to tap; the padding gives back the 12 pt it
    // adds, so the header is as tall either way.
    padding: action == null
        ? const EdgeInsetsDirectional.fromSTEB(4, 8, 0, 6)
        : const EdgeInsetsDirectional.fromSTEB(4, 2, 0, 0),
    child: Row(
      children: [
        Semantics(
          header: true,
          child: Text(
            title,
            style: TextStyle(
              color: Nova.text,
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        if (caption != null) ...[
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              caption,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: Nova.tertiary, fontSize: 13),
            ),
          ),
        ],
        const Spacer(),
        if (action != null)
          NovaPressable(
            onTap: onAction,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    action,
                    style: TextStyle(color: Nova.secondary, fontSize: 14),
                  ),
                  Icon(
                    LucideIcons.chevronRight,
                    size: 15,
                    color: Nova.tertiary,
                  ),
                ],
              ),
            ),
          ),
      ],
    ),
  );
}

/// The computer card (board mobile-ia-1205 ③, three states): online with a
/// green dot, offline with when it was last there, or none yet with a way
/// to connect one. The status is decided by the caller ([MyDeviceStatus]).
class MyDeviceCard extends StatelessWidget {
  const MyDeviceCard({
    super.key,
    required this.status,
    this.language = 'zh',
    this.assistantName = defaultAssistantName,
    this.onTap,
    this.onConnect,
    this.now,
  });
  final MyDeviceStatus status;
  final String language, assistantName;
  final VoidCallback? onTap, onConnect;

  /// The clock "3 hours ago" is read against (tests).
  final DateTime? now;

  String t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) {
    final name = status.name;
    final note = name == null
        ? null
        : status.online
        ? t(
            named('NearSide 可在此电脑上读写文件、运行浏览器。', assistantName),
            '$assistantName can use files and a browser on this computer.',
          )
        : t(
            '电脑合盖或断网期间，相关任务将排队，恢复后继续。',
            'While the computer is asleep or offline, tasks that need it are queued and resume once it is back.',
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NovaPressable(
          key: const ValueKey('my-device-card'),
          onTap: name == null ? onConnect : onTap,
          child: Container(
            decoration: BoxDecoration(
              color: Nova.cell,
              borderRadius: BorderRadius.circular(NovaRadius.panel),
            ),
            padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: Nova.inset,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    LucideIcons.laptop,
                    size: 22,
                    color: name == null ? Nova.tertiary : Nova.text,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name ?? t('未连接电脑', 'No computer connected'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Nova.text,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      _state(),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (name == null)
                  Text(
                    t('连接电脑', 'Connect computer'),
                    key: const ValueKey('my-device-card.connect'),
                    style: TextStyle(
                      color: Nova.accent,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  )
                else if (onTap != null)
                  const CupertinoListTileChevron(),
              ],
            ),
          ),
        ),
        if (note != null)
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(4, 8, 4, 0),
            child: Text(note, style: NovaText.caption),
          ),
      ],
    );
  }

  Widget _state() {
    if (status.name == null) {
      return Text(
        t('连接后可执行长时间任务', 'Connect one to run long tasks'),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: NovaText.caption,
      );
    }
    if (status.online) {
      return Row(
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: Nova.ok, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            t('在线', 'Online'),
            style: TextStyle(color: Nova.ok, fontSize: 13),
          ),
        ],
      );
    }
    final at = status.lastSeen;
    final ago = at == null
        ? ''
        : relativeTime(at.toIso8601String(), language, now: now);
    return Text(
      ago.isEmpty
          ? t('离线', 'Offline')
          : t('离线 · 上次连接 $ago', 'Offline · last seen $ago'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: NovaText.caption,
    );
  }
}
