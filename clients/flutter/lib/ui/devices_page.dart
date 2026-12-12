import 'dart:async';
import 'hub_failure_text.dart';
import 'dart:convert';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../ledger/ledger.dart' show LedgerFailure;
import '../personal/life_host.dart';
import '../sync/background_owner.dart';
import '../sync/device_targets.dart';
import '../sync/hub_client.dart';
import '../sync/owner_prefs.dart';
import '../sync/removed_notice.dart';
import '../sync/space_sync.dart';
import 'components.dart';
import 'device_picker_sheet.dart';
import 'home_header.dart' show HeaderKey;
import 'join_space_page.dart';
import 'motion.dart';
import 'my_overview.dart' show MyDeviceStatus;
import 'sync_pages.dart';
import 'sync_server_page.dart';
import 'theme.dart';

/// What went wrong turning sync on, joining or removing, by its cause: only
/// an unreachable hub reads as offline.
/// Why a device cannot sort memories, from the reason its `device.<id>`
/// entry carries (runtime settings-sync.ts); an unknown or missing one gets
/// the general words.
String extractionOffText(String? reason, String language) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  return switch (reason) {
    'no_memory_key' => t('未配置记忆模型密钥', 'No memory model key configured'),
    'memory_off' => t('该设备已关闭记忆功能', 'Memory is turned off on that device'),
    'memory_remote' => t('记忆在远程服务上整理', 'Memory runs on a remote service'),
    'memory_config' => t('记忆设置有误', 'Memory settings need fixing'),
    _ => t('该设备无法整理记忆', "That device can't sort memories"),
  };
}

String syncFailureText(Object failure, String language) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  if (hubWaitText(failure, language) case final wait?) return wait;
  return switch (failure) {
    HubFailure(unreachable: true) => t(
      '无法连接同步服务器，请联网后重试',
      'Can’t reach the sync server. Try again when online.',
    ),
    HubFailure(:final code) => t(
      '同步服务器拒绝了请求（$code）',
      'The sync server refused ($code)',
    ),
    LedgerFailure() || StateError() => t(
      '本机数据尚未就绪，请稍后重试',
      'This device’s data isn’t ready yet. Try again shortly.',
    ),
    _ => t('操作未完成，请重试', 'The operation didn’t finish. Try again.'),
  };
}

/// S2 board B ①: every device in the Space; adding and removing happen here.
/// Sync state shows only when something needs attention (board B ③a).
class DevicesPage extends StatefulWidget {
  const DevicesPage({
    super.key,
    required this.host,
    this.language = 'zh',
    this.onReplaceKeys,
  });
  final LifeHost host;
  final String language;

  /// Board B ①「去更换密钥」: opens the model services (keys and accounts).
  final VoidCallback? onReplaceKeys;
  @override
  State<DevicesPage> createState() => _DevicesPageState();
}

class _DevicesPageState extends State<DevicesPage> {
  bool busy = false;

  /// Busy on a join rather than an add: 添加设备 keeps its own words.
  bool joining = false;
  String? error;

  /// The link and its health when [error] was shown; once either moves on,
  /// the error is stale and no longer shown.
  (SpaceSync?, SyncHealth?)? _errorWhen;
  (SpaceSync?, SyncHealth?) get _now => (host.sync, host.sync?.health);
  void _fail(Object failure) {
    if (!mounted) return;
    setState(() {
      error = syncFailureText(failure, widget.language);
      _errorWhen = _now;
    });
  }

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  LifeHost get host => widget.host;

  @override
  void initState() {
    super.initState();
    host.addListener(_changed);
    host.markRemovedSeen(devices: true);
    unawaited(host.openLedger().then((_) => _changed()).catchError((_) {}));
    if (!host.syncPrefsRead) unawaited(host.readSyncPrefs());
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

  /// The first device added turns sync on, quietly: the QR comes up once
  /// the Space exists, and the recovery code waits on a card until saved
  /// (board official-hub-1205 A②④).
  Future<void> _add() async {
    var link = host.sync;
    // Removed by another device: the notice above offers the way back.
    if (link?.removed == true) return;
    if (link == null) {
      setState(() {
        busy = true;
        error = null;
      });
      try {
        await host.readSyncPrefs();
        // A join that finished on the hub but not here: finish it rather
        // than make a second Space over it. A binding that can't be read
        // now (keychain locked, ledger not open) stops here: going on would
        // write a new Space over it.
        if (!await host.adoptSavedBinding()) {
          if (!mounted) return;
          // A build with no server of its own: pick one first, then go on.
          if (host.chosenHub.isEmpty) {
            setState(() => busy = false);
            await _server();
            // An address typed and left with the back button is still checked.
            await host.hubSaving;
            if (host.chosenHub.isEmpty || !mounted) return;
            setState(() => busy = true);
          }
          await host.createSyncedSpace(host.chosenHub);
        }
      } catch (failure) {
        _fail(failure);
        return;
      } finally {
        if (mounted) setState(() => busy = false);
      }
      link = host.sync;
      if (link == null || !mounted) return;
    }
    await Navigator.of(context).push<bool>(
      novaRoute((_) => AddDevicePage(sync: link!, language: widget.language)),
    );
    _changed();
  }

  Future<void> _server() => Navigator.of(context).push<void>(
    novaRoute((_) => SyncServerPage(host: host, language: widget.language)),
  );

  Future<void> _recovery(String code) async {
    final saved = await showRecoveryCode(
      context,
      code: code,
      language: widget.language,
    );
    if (saved) await host.recoverySaved();
  }

  /// This device joins a Space that already exists elsewhere; what it has is
  /// merged in.
  Future<void> _joinOther() async {
    if (busy) return;
    setState(() {
      busy = joining = true;
      error = null;
    });
    try {
      // Alone in a Space of its own: the join keeps its binding where this
      // one is, so the solo Space goes to make room, but only once the other
      // device has admitted this one. Backing out, a stale code or a refusal
      // leaves it as it was.
      final solo = switch (host.sync) {
        final link? when !link.removed && _alone(link) => link,
        _ => null,
      };
      final directory = await host.syncDirectory();
      // Opened now, before the join saves a binding: opening it afterwards
      // would find a binding without a decided plan and drop it.
      final ledger = await host.openLedger();
      if (!mounted) return;
      final link = await openJoinSpace(
        context,
        language: widget.language,
        localSpace: host.syncSpaceId,
        directory: directory,
        hasContent: true,
        // 11 §10.1: what this phone has, compared with the Space once read.
        localState: () async {
          if (ledger == null || !ledger.available) return null;
          return jsonDecode(jsonEncode(ledger.state)) as Map<String, dynamic>;
        },
        beforeBind: solo == null
            ? null
            : () async {
                if (identical(host.sync, solo)) await host.eraseSyncedSpace();
              },
      );
      if (link == null || !mounted) return;
      await host.joinSyncedSpace(link);
    } catch (failure) {
      // The binding is saved: the ledger finishes the join the next time it
      // opens, or 添加设备 does now.
      _fail(failure);
    } finally {
      if (mounted) setState(() => busy = joining = false);
    }
  }

  /// Asks before [_remove]: neither the swipe nor a tap removes on its own.
  /// One at a time: a second swipe or tap while one is asked is ignored.
  Future<bool> _confirmRemove(SpaceSync link, String device) async {
    if (_removing) return false;
    _removing = true;
    try {
      final name = deviceLabel(link, device, widget.language);
      final sure = await confirmDeviceRemoval(
        context,
        name: name,
        language: widget.language,
      );
      if (!sure || !mounted) return false;
      // The Space as it is now: left, rejoined or removed while asking means
      // the device is not ours to remove through the old link.
      final current = host.sync;
      if (!identical(current, link) ||
          current!.removed ||
          !current.chain.members.containsKey(device)) {
        return false;
      }
      return await _remove(current, device);
    } finally {
      _removing = false;
    }
  }

  bool _removing = false;

  /// No other device in [link]'s Space.
  bool _alone(SpaceSync link) =>
      link.chain.members.keys.every((d) => d == link.device);

  Future<bool> _remove(SpaceSync link, String device) async {
    final name = deviceLabel(link, device, widget.language);
    try {
      await link.remove(device);
    } catch (failure) {
      _fail(failure);
      return false;
    }
    if (!mounted) return true;
    await showNovaSheet<void>(
      context,
      useSafeArea: false,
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
                  '该设备将无法读取新内容。它曾获取的模型密钥和连接器授权建议更换。',
                  'The device can no longer read new content. Replacing the model keys and connector grants it received is recommended.',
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
                    child: Text(t('更换密钥', 'Replace keys')),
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
        '已 $hours 小时无法连接同步服务器。本机可正常使用，联网后自动同步。',
        'Can’t reach the sync server for $hours h. This device works normally and syncs once online.',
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
                    '$by 已将本机移出“${notice.space}”',
                    '$by removed this device from “${notice.space}”',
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
              '现有内容保留在本机，之后不再同步。如需同步，请重新加入。',
              'Existing content stays on this device and no longer syncs. To sync again, rejoin.',
            ),
            style: NovaText.body.copyWith(color: Nova.secondary),
          ),
          const SizedBox(height: 12),
          FilledButton(
            key: const ValueKey('devices.removed.rejoin'),
            onPressed: busy ? null : () => unawaited(_joinOther()),
            child: Text(t('重新加入', 'Join again')),
          ),
        ],
      ),
    );
  }

  /// Board settings-C ②: this device as the page's one raised card, its
  /// sync state on a chip and the main way on as its buttons.
  Widget _thisDevice(SpaceSync? link, {required bool alone}) {
    final (label, tone) = switch (link?.health) {
      null ||
      SyncHealth.local => (t('仅本机', 'This device only'), NovaTone.neutral),
      SyncHealth.syncing => (t('同步中', 'Syncing'), NovaTone.active),
      SyncHealth.synced => (
        switch (link!.lastSynced) {
          final at? =>
            t('已同步 · ', 'Synced · ') +
                relativeTime(at.toIso8601String(), widget.language),
          null => t('已同步', 'Synced'),
        },
        NovaTone.success,
      ),
      SyncHealth.offline => (t('离线', 'Offline'), NovaTone.warning),
      SyncHealth.failed => (t('同步出错', 'Sync failed'), NovaTone.danger),
    };
    final adding = busy && !joining
        ? t('正在准备…', 'Preparing…')
        : t('添加设备', 'Add device');
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
      child: DecoratedBox(
        key: const ValueKey('devices.this'),
        decoration: novaSurface(context, level: NovaLevel.resting),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  // Neutral: on this card colour is the sync state's alone.
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: Nova.inset,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: SizedBox(
                      width: 48,
                      height: 48,
                      child: Icon(
                        deviceIcon(thisDeviceKind),
                        size: 24,
                        color: Nova.text,
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          t('本机', 'This device'),
                          style: NovaText.body.copyWith(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 5),
                        NovaStatusChip(label, tone: tone),
                      ],
                    ),
                  ),
                ],
              ),
              // Alone in its Space too: the computer shows the code, so the
              // phone must be able to scan it.
              if (alone) ...[
                const SizedBox(height: 12),
                Text(
                  t(
                    '与电脑或其他手机同步对话与记忆。',
                    'Sync chats and memories with a computer or another phone.',
                  ),
                  style: NovaText.body.copyWith(
                    color: Nova.secondary,
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 14),
                ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 50),
                  child: FilledButton(
                    key: const ValueKey('devices.join'),
                    onPressed: busy ? null : () => unawaited(_joinOther()),
                    child: Text(t('扫码连接电脑', 'Scan to connect a computer')),
                  ),
                ),
                const SizedBox(height: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 50),
                  child: FilledButton.tonal(
                    key: const ValueKey('devices.add'),
                    style: FilledButton.styleFrom(
                      backgroundColor: Nova.wash,
                      foregroundColor: Nova.accentInk,
                    ),
                    onPressed: busy ? null : () => unawaited(_add()),
                    child: Text(adding),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Board cross-device-1206 ①: who does [work]. A tap picks Automatic or a
  /// device; one that cannot (no memory models) is greyed with why.
  Widget _ownerTile(
    SpaceSync link,
    List<SpaceDevice> devices,
    BackgroundWork work, {
    required IconData icon,
    required String title,
  }) {
    final prefs = OwnerPrefsStore.of(link.directory);
    final chosen = prefs.of(work);
    final owner = link.ownerOf(work);
    String name(String d) => deviceLabel(link, d, widget.language);
    final known = devices.any((d) => d.device == chosen);
    return NovaTile(
      key: ValueKey('devices.owner.${work.name}'),
      leading: NovaIconTile(icon, color: NovaHue.conversation),
      title: title,
      titleDetail: chosen == 'auto'
          ? t('自动', 'Automatic')
          : known
          ? name(chosen)
          // A device removed since: said so, so picking another is a change.
          : t('${name(chosen)}（已移除）', '${name(chosen)} (removed)'),
      subtitle: switch (owner) {
        final o? => Text(
          work == BackgroundWork.all
              ? t(
                  '由 ${name(o)} 执行（含日记与资讯）',
                  'Runs on ${name(o)}, including the diary and news',
                )
              : t('由 ${name(o)} 执行', 'Runs on ${name(o)}'),
        ),
        null => null,
      },
      trailing: const CupertinoListTileChevron(),
      onTap: () => unawaited(_pickOwner(link, devices, work, title)),
    );
  }

  /// A choice still names a device removed since: kept in view so it can be
  /// set back to Automatic.
  bool _choosesRemoved(SpaceSync link, List<SpaceDevice> devices) {
    final prefs = OwnerPrefsStore.of(link.directory);
    return [BackgroundWork.extraction, BackgroundWork.all].any((work) {
      final chosen = prefs.of(work);
      return chosen != 'auto' && !devices.any((d) => d.device == chosen);
    });
  }

  Future<void> _pickOwner(
    SpaceSync link,
    List<SpaceDevice> devices,
    BackgroundWork work,
    String title,
  ) async {
    final prefs = OwnerPrefsStore.of(link.directory);
    final owner = link.ownerOf(work);
    final picked = await pickDeviceSheet(
      context,
      title: work == BackgroundWork.extraction
          ? t('记忆整理设备', 'Memory sorting device')
          : t('定时任务设备', 'Scheduled task device'),
      keyPrefix: 'devices.owner.${work.name}',
      current: prefs.of(work),
      footer: work == BackgroundWork.extraction
          ? t(
              '记忆整理耗电较多，建议选择持续开机的电脑。',
              'Memory sorting uses more power. An always-on computer is recommended.',
            )
          : t(
              '定时任务选择「自动」时，使用此处设置的设备。',
              'Scheduled tasks set to Automatic use the device set here.',
            ),
      options: [
        automaticOption(
          widget.language,
          owner == null ? null : deviceLabel(link, owner, widget.language),
        ),
        for (final d in devices)
          deviceOption(
            d,
            widget.language,
            title: deviceLabel(link, d.device, widget.language),
            disabled:
                work == BackgroundWork.extraction &&
                    link.extractionOff.contains(d.device)
                ? extractionOffText(
                    link.extractionReasons[d.device],
                    widget.language,
                  )
                : null,
          ),
      ],
    );
    // Left or switched Space while the sheet was open: not this one's choice.
    if (picked == null || !mounted) return;
    if (!identical(host.sync, link) || link.removed) return;
    // A device removed while the sheet was open is not chosen.
    if (picked != 'auto' && !link.chain.members.containsKey(picked)) return;
    await prefs.set(work, picked);
    link.ownerPreferences = prefs.all;
    link.roundNow();
    _changed();
  }

  Widget _build(BuildContext context) {
    // Removed and still leaving: already shown as the local Space it becomes.
    final link = host.sync?.removed == true ? null : host.sync;
    final notice = host.removedNotice;
    final problem = link == null ? null : _problem(link);
    final recovery = host.pendingRecovery;
    final shownError = _errorWhen == _now ? error : null;
    final others = link == null
        ? const <String>[]
        : [
            for (final d in link.chain.members.keys)
              if (d != link.device) d,
          ];
    final devices = devicesOf(link);
    return NovaPage(
      title: t('设备', 'Devices'),
      hue: NovaHue.devices,
      // Adding a device is the page's own action, so it sits in the bar.
      // Before the first sync the card's two buttons lead instead.
      actions: [
        if (link != null) ...[
          HeaderKey(
            key: const ValueKey('devices.add'),
            tooltip: busy && !joining
                ? t('正在准备…', 'Preparing…')
                : t('添加设备', 'Add device'),
            icon: busy ? null : LucideIcons.plus,
            glyph: busy ? const CupertinoActivityIndicator(radius: 9) : null,
            onPressed: busy ? null : () => unawaited(_add()),
          ),
          const SizedBox(width: 12),
        ],
      ],
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.only(bottom: 28),
          children: [
            if (notice != null) _removedCard(notice),
            _thisDevice(link, alone: others.isEmpty),
            if (problem != null) NovaNotice(problem, tone: NovaTone.warning),
            // The round still syncs; only these logs wait for a newer hub.
            if (link != null && link.hubMissingLogs.isNotEmpty)
              NovaNotice(
                key: const ValueKey('devices.hubOutdated'),
                t(
                  '加密服务器版本过旧：手机的原料和电脑整理的朝暮、画像暂时无法跨设备同步，其他功能不受影响。',
                  'The sync server is out of date: phone sources and the computer’s Days and profile can’t sync across devices yet. Other features are unaffected.',
                ),
                tone: NovaTone.warning,
              ),
            if (shownError != null) NovaNotice(shownError),
            if (link != null && recovery != null)
              RecoveryCard(
                language: widget.language,
                onOpen: () => unawaited(_recovery(recovery)),
              ),
            if (others.isNotEmpty)
              NovaSection(
                header: t('空间里的其他设备', 'OTHER DEVICES IN THIS SPACE'),
                footer: t(
                  '左滑或轻点可移除设备。',
                  'Swipe left or tap to remove a device.',
                ),
                children: [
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
                      confirmDismiss: (_) => _confirmRemove(link, d),
                      child: NovaTile(
                        onTap: () => unawaited(_confirmRemove(link, d)),
                        leading: NovaIconTile(switch (devices
                            .where((x) => x.device == d)
                            .firstOrNull) {
                          final x? => deviceIcon(x.kind),
                          null => LucideIcons.monitorSmartphone,
                        }),
                        title: deviceLabel(link!, d, widget.language),
                        subtitle: switch ((
                          devices.where((x) => x.device == d).firstOrNull,
                          joinedAt(link.chain, d),
                        )) {
                          (final x?, _) when x.seen != null => PresenceText(
                            x,
                            language: widget.language,
                          ),
                          (_, final at?) => Text(
                            t('加入于 ', 'Joined ') +
                                relativeTime(
                                  at.toIso8601String(),
                                  widget.language,
                                ),
                          ),
                          _ => null,
                        },
                      ),
                    ),
                ],
              ),
            if (link != null &&
                (hasOtherDevices(devices) || _choosesRemoved(link, devices)))
              NovaSection(
                header: t('后台任务执行设备', 'BACKGROUND WORK'),
                infoLabel: t('说明', 'Explain'),
                footer: t(
                  '所选设备离线后由其他在线设备接管：记忆整理 30 分钟后，其余任务 2 天后。',
                  'If the chosen device goes offline, another online device takes over: '
                      'memory sorting after 30 minutes, other tasks after 2 days.',
                ),
                children: [
                  _ownerTile(
                    link,
                    devices,
                    BackgroundWork.extraction,
                    icon: LucideIcons.brain,
                    title: t('记忆整理', 'Memories'),
                  ),
                  _ownerTile(
                    link,
                    devices,
                    BackgroundWork.all,
                    icon: LucideIcons.clock,
                    title: t('定时任务', 'Scheduled tasks'),
                  ),
                ],
              ),
            NovaSection(
              children: [
                NovaTile(
                  key: const ValueKey('devices.server'),
                  title: t('同步服务器', 'Sync server'),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (switch (link?.hubUrl ?? host.chosenHub) {
                            '' => null,
                            final url => hubName(url, widget.language),
                          }
                          case final name?)
                        Text(
                          name,
                          style: TextStyle(color: Nova.secondary, fontSize: 15),
                        ),
                      const SizedBox(width: 6),
                      const CupertinoListTileChevron(),
                    ],
                  ),
                  onTap: () => unawaited(_server().then((_) => _changed())),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The 我的 tab's device card for [link]: the most recently seen desktop of
/// the Space, online when the hub heard from it within [onlineWithin]. This
/// phone never shows. Null while it is not yet known which devices are
/// computers (before the first round): the card waits rather than show a
/// phone as an offline computer.
MyDeviceStatus? myDeviceStatus(
  SpaceSync? link, {
  required String language,
  DateTime? now,
  Duration onlineWithin = const Duration(minutes: 5),
}) {
  if (link == null || link.removed) return const MyDeviceStatus.none();
  return myDeviceStatusOf(
    others: [
      for (final d in link.chain.members.keys)
        if (d != link.device) d,
    ],
    seen: link.seenDevices,
    label: (d) => deviceLabel(link, d, language),
    now: now,
    onlineWithin: onlineWithin,
  );
}

/// [myDeviceStatus] over plain data: [others] are the Space's other
/// members, [seen] when the hub last heard from each and what kind it is
/// (empty before the first round). Only a member whose kind is `desktop`
/// counts as a computer.
MyDeviceStatus? myDeviceStatusOf({
  required List<String> others,
  required Map<String, ({DateTime at, String? kind})> seen,
  required String Function(String device) label,
  DateTime? now,
  Duration onlineWithin = const Duration(minutes: 5),
}) {
  if (others.isEmpty) return const MyDeviceStatus.none();
  // Kinds come with the first round; until then nobody is known to be a
  // computer, nor known not to be.
  if (seen.isEmpty) return null;
  String? newest;
  for (final d in others) {
    final s = seen[d];
    if (s == null || s.kind != 'desktop') continue;
    if (newest == null || s.at.isAfter(seen[newest]!.at)) newest = d;
  }
  if (newest == null) return const MyDeviceStatus.none();
  final at = seen[newest]!.at;
  return MyDeviceStatus(
    name: label(newest),
    online: (now ?? DateTime.now()).difference(at) <= onlineWithin,
    lastSeen: at,
  );
}

/// The action sheet before a device leaves the Space: a removed device sees
/// nothing new until it joins again. True only on 移除.
Future<bool> confirmDeviceRemoval(
  BuildContext context, {
  required String name,
  required String language,
}) async {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  final choice = await showNovaActions(
    context,
    language: language,
    title: t(
      '移除「$name」？移除后该设备无法读取空间内的新内容，可随时重新加入。',
      'Remove “$name”? It will no longer read new content in this Space. It can rejoin at any time.',
    ),
    actions: [(value: 'remove', label: t('移除', 'Remove'), destructive: true)],
    cancelLabel: t('取消', 'Cancel'),
  );
  return choice == 'remove';
}
