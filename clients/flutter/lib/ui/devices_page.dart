import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../personal/life_host.dart';
import '../sync/background_owner.dart';
import '../sync/removed_notice.dart';
import '../sync/space_sync.dart';
import 'components.dart';
import 'join_space_page.dart';
import 'local_tasks.dart';
import 'sync_pages.dart';
import 'theme.dart';

/// How to run a sync server of one's own (docs/zh-CN/deployment).
const selfHostedHubGuide =
    'https://github.com/deepnovacore/NovaPersonalAgent/blob/main/docs/zh-CN/deployment/self-hosted-hub.md';

/// S2 board B ①: every device in the Space; adding and removing happen here.
/// Sync state shows only when something needs attention (board B ③a).
class DevicesPage extends StatefulWidget {
  const DevicesPage({
    super.key,
    required this.host,
    this.language = 'zh',
    this.onReplaceKeys,
    this.officialHub = configuredHub,
  });
  final LifeHost host;
  final String language;

  /// The hub「添加设备」uses without asking: the build's official one, empty
  /// in public source.
  final String officialHub;

  /// Board B ①「去更换密钥」: opens the model services (keys and accounts).
  final VoidCallback? onReplaceKeys;
  @override
  State<DevicesPage> createState() => _DevicesPageState();
}

class _DevicesPageState extends State<DevicesPage> {
  bool busy = false;
  String? error;
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  LifeHost get host => widget.host;

  @override
  void initState() {
    super.initState();
    host.addListener(_changed);
    host.markRemovedSeen(devices: true);
    unawaited(host.openLedger().then((_) => _changed()).catchError((_) {}));
    unawaited(host.sync?.refreshChain().catchError((_) {}));
  }

  @override
  void dispose() {
    host.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// The first device added turns sync on: the recovery code shows once.
  /// [ownHub] is the user's own sync server, chosen under 高级; otherwise the
  /// official one, or asked when the build has none.
  Future<void> _add({bool ownHub = false}) async {
    var link = host.sync;
    if (link == null) {
      final hub = !ownHub && widget.officialHub.isNotEmpty
          ? widget.officialHub
          : await _askHub();
      if (hub == null || hub.isEmpty || !mounted) return;
      setState(() {
        busy = true;
        error = null;
      });
      try {
        final code = await host.createSyncedSpace(hub);
        if (!mounted) return;
        await showRecoveryCode(context, code: code, language: widget.language);
      } catch (failure) {
        if (mounted) {
          setState(
            () => error = t(
              '连不上同步服务器，联网后再试',
              'Can’t reach the sync server. Try again when online.',
            ),
          );
        }
        return;
      } finally {
        if (mounted) setState(() => busy = false);
      }
      link = host.sync;
      if (link == null || !mounted) return;
    }
    await Navigator.of(context).push<bool>(
      CupertinoPageRoute(
        builder: (_) => AddDevicePage(sync: link!, language: widget.language),
      ),
    );
    _changed();
  }

  Future<String?> _askHub() => editTextSheet(
    context,
    language: widget.language,
    title: t('同步服务器地址', 'Sync server address'),
    hint: 'https://',
    footer: Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text.rich(
        TextSpan(
          style: NovaText.caption.copyWith(color: Nova.secondary),
          children: [
            TextSpan(
              text: t(
                '同步服务器只转发加密后的数据，看不到内容。',
                'The sync server only relays encrypted data and can’t read it. ',
              ),
            ),
            TextSpan(
              text: t('如何搭建自己的同步服务器 ›', 'How to run your own ›'),
              style: TextStyle(color: Nova.accent),
              recognizer: TapGestureRecognizer()
                ..onTap = () => unawaited(
                  launchUrl(
                    Uri.parse(selfHostedHubGuide),
                    mode: LaunchMode.externalApplication,
                  ),
                ),
            ),
          ],
        ),
        key: const ValueKey('devices.hub.help'),
      ),
    ),
  );

  /// This device joins a Space that already exists elsewhere; what it has is
  /// merged in.
  Future<void> _joinOther() async {
    final directory = await host.syncDirectory();
    if (!mounted) return;
    final link = await openJoinSpace(
      context,
      language: widget.language,
      localSpace: host.syncSpaceId,
      directory: directory,
      hasContent: true,
    );
    if (link == null) return;
    try {
      await host.joinSyncedSpace(link);
    } catch (_) {
      // The ledger finishes the join the next time it opens.
    }
    _changed();
  }

  Future<bool> _remove(SpaceSync link, String device) async {
    final name = deviceLabel(link, device, widget.language);
    try {
      await link.remove(device);
    } catch (_) {
      if (mounted) {
        setState(
          () => error = t(
            '没能移除，联网后再试',
            'Couldn’t remove. Try again when online.',
          ),
        );
      }
      return false;
    }
    if (!mounted) return true;
    await showModalBottomSheet<void>(
      context: context,
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(t('已移除 $name', 'Removed $name'), style: NovaText.heading),
              const SizedBox(height: 8),
              Text(
                t(
                  '它之后读不到新的内容。它之前拿到过模型密钥和连接器授权，建议换掉。',
                  'It can’t read anything new. It had your model keys and connector grants before, so consider replacing them.',
                ),
                style: NovaText.body.copyWith(color: Nova.secondary),
              ),
              const SizedBox(height: 20),
              if (widget.onReplaceKeys case final replace?) ...[
                SizedBox(
                  height: 52,
                  child: FilledButton(
                    onPressed: () {
                      Navigator.pop(sheet);
                      replace();
                    },
                    child: Text(t('去更换密钥', 'Replace keys')),
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 52,
                  child: TextButton(
                    onPressed: () => Navigator.pop(sheet),
                    child: Text(t('知道了', 'OK')),
                  ),
                ),
              ] else
                SizedBox(
                  height: 52,
                  child: FilledButton(
                    onPressed: () => Navigator.pop(sheet),
                    child: Text(t('知道了', 'OK')),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    return true;
  }

  String? _problem(SpaceSync link) {
    final last = link.lastSynced;
    if (link.health == SyncHealth.offline &&
        last != null &&
        DateTime.now().difference(last) > const Duration(hours: 1)) {
      final hours = DateTime.now().difference(last).inHours;
      return t(
        '连不上同步服务器（已 $hours 小时）。这台设备照常可用，联网后自动补上。',
        'Can’t reach the sync server ($hours h). This device works as usual and catches up once online.',
      );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: host.sync ?? host,
    builder: (context, _) => _build(context),
  );

  /// Board space-removed-1205 C: who removed this phone, that its content
  /// stayed, and the one way back.
  Widget _removedCard(RemovedNotice notice) {
    final by = notice.by ?? t('另一台设备', 'Another device');
    return NovaCard(
      key: const ValueKey('devices.removed'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  t(
                    '$by 把这台手机移出了“${notice.space}”',
                    '$by removed this phone from “${notice.space}”',
                  ),
                  style: NovaText.body.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              GestureDetector(
                key: const ValueKey('devices.removed.dismiss'),
                behavior: HitTestBehavior.opaque,
                onTap: host.dismissRemovedNotice,
                child: Padding(
                  padding: const EdgeInsets.only(left: 12),
                  child: Icon(LucideIcons.x, size: 18, color: Nova.secondary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            t(
              '内容都还在这台手机上，之后只留在本机。想继续同步，可以重新加入。',
              'Everything is still on this phone and stays here from now on. To sync again, join again.',
            ),
            style: NovaText.body.copyWith(color: Nova.secondary),
          ),
          const SizedBox(height: 12),
          FilledButton(
            key: const ValueKey('devices.removed.rejoin'),
            onPressed: () => unawaited(_joinOther()),
            child: Text(t('重新加入', 'Join again')),
          ),
        ],
      ),
    );
  }

  Widget _build(BuildContext context) {
    // Removed and still leaving: already shown as the local Space it becomes.
    final link = host.sync?.removed == true ? null : host.sync;
    final notice = host.removedNotice;
    final problem = link == null ? null : _problem(link);
    final others = link == null
        ? const <String>[]
        : [
            for (final d in link.chain.members.keys)
              if (d != link.device) d,
          ];
    return NovaPage(
      title: t('设备', 'Devices'),
      body: SafeArea(
        child: ListView(
          children: [
            if (notice != null) _removedCard(notice),
            NovaSection(
              children: [
                NovaTile(
                  leading: const NovaIconTile(LucideIcons.smartphone),
                  title: t('这台设备', 'This device'),
                  subtitle: Text(t('本机', 'Here')),
                ),
                if (link != null)
                  for (final d in others)
                    Dismissible(
                      key: ValueKey('device.$d'),
                      direction: DismissDirection.endToStart,
                      background: Container(
                        color: Nova.red,
                        alignment: Alignment.centerRight,
                        padding: const EdgeInsets.only(right: 20),
                        child: Text(
                          t('移除', 'Remove'),
                          style: const TextStyle(color: Colors.white),
                        ),
                      ),
                      confirmDismiss: (_) => _remove(link, d),
                      child: NovaTile(
                        leading: const NovaIconTile(
                          LucideIcons.monitorSmartphone,
                        ),
                        title: deviceLabel(link, d, widget.language),
                        subtitle: switch (joinedAt(link.chain, d)) {
                          final at? => Text(
                            t('加入于 ', 'Joined ') +
                                relativeTime(
                                  at.toIso8601String(),
                                  widget.language,
                                ),
                          ),
                          null => null,
                        },
                      ),
                    ),
                NovaTile(
                  key: const ValueKey('devices.add'),
                  leading: const NovaIconTile(LucideIcons.plus),
                  title: busy
                      ? t('正在准备…', 'Preparing…')
                      : t('添加设备', 'Add device'),
                  onTap: busy ? null : () => unawaited(_add()),
                ),
              ],
            ),
            if (problem != null) NovaNotice(problem, tone: NovaTone.warning),
            if (error != null) NovaNotice(error!),
            if (link == null)
              NovaSection(
                children: [
                  NovaTile(
                    key: const ValueKey('devices.join'),
                    leading: const NovaIconTile(LucideIcons.scanLine),
                    title: t('加入另一台设备上的空间', 'Join a Space from another device'),
                    trailing: const CupertinoListTileChevron(),
                    onTap: () => unawaited(_joinOther()),
                  ),
                ],
              ),
            if (link != null && link.chain.members.length > 1)
              NovaSection(
                header: t('后台整理与定时', 'BACKGROUND WORK'),
                children: [
                  NovaTile(
                    leading: const NovaIconTile(LucideIcons.clock),
                    title: t('交给', 'Handled by'),
                    titleDetail: t('自动', 'Automatic'),
                    subtitle: switch (link.ownerOf(BackgroundWork.all)) {
                      final owner? => Text(
                        t('现在由', 'Now on ') +
                            deviceLabel(link, owner, widget.language) +
                            t('负责', ''),
                      ),
                      null => null,
                    },
                  ),
                ],
              ),
            NovaSection(
              header: t('其他', 'OTHER'),
              children: [
                NovaTile(
                  leading: const NovaIconTile(LucideIcons.circlePlay),
                  title: t('任务与执行记录', 'Tasks and activity'),
                  trailing: const CupertinoListTileChevron(),
                  onTap: () => Navigator.push<void>(
                    context,
                    CupertinoPageRoute(
                      builder: (_) => LocalTasksPage(
                        life: host.repo,
                        language: widget.language,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            NovaSection(
              header: t('高级', 'ADVANCED'),
              children: [
                if (link != null)
                  NovaTile(
                    leading: const NovaIconTile(LucideIcons.server),
                    title: t('同步服务器', 'Sync server'),
                    subtitle: Text(link.hubUrl),
                  )
                else
                  NovaTile(
                    key: const ValueKey('devices.ownHub'),
                    leading: const NovaIconTile(LucideIcons.server),
                    title: t('使用自己的同步服务器', 'Use your own sync server'),
                    subtitle: Text(
                      t('默认用官方服务器，不用改', 'The official one works by default'),
                    ),
                    trailing: const CupertinoListTileChevron(),
                    onTap: busy ? null : () => unawaited(_add(ownHub: true)),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
