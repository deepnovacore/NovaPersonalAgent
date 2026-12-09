import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart' show ScaffoldMessenger, SnackBar;

import '../sync/device_calls.dart' show DeviceCallError;
import '../ui/components.dart';
import '../ui/theme.dart';

// Development builds only: proactive messages, digest slots and briefs are
// written by the runtime of the device that owns the Space's background work
// (a computer); the phone has none of that logic. The developer page asks
// that device with the `dev.proactive` call, which it serves only when
// started with NEARSIDE_DEV_PROACTIVE=1. What it writes reaches this phone
// like any proactive message: through the conversation sync and one push.

/// The device that owns background work, reachable with a device call.
class DevProactiveOwner {
  const DevProactiveOwner({required this.name, required this.call});
  final String name;
  final Future<Object?> Function(
    String method,
    Object? params, {
    required Duration timeout,
  })
  call;
}

/// One forced run: the action the owner knows and how the page names it.
typedef DevProactiveCase = ({String action, String zh, String en});

const devProactiveCases = <DevProactiveCase>[
  (action: 'message', zh: '立即送达一条主动消息', en: 'Deliver a proactive message now'),
  (action: 'digest:morning', zh: '早间时段汇总', en: 'Morning digest'),
  (action: 'digest:afternoon', zh: '13:30 时段汇总', en: '13:30 digest'),
  (action: 'digest:evening', zh: '晚间时段汇总', en: 'Evening digest'),
  (
    action: 'brief:outlook',
    zh: '立即生成早报（今日前瞻）',
    en: 'Write the morning brief now',
  ),
  (
    action: 'brief:review',
    zh: '立即生成晚报（今日回顾）',
    en: 'Write the evening brief now',
  ),
];

/// Starts [action] on [owner] and waits for its outcome: the owner's status
/// map, or `{state: 'timeout'}` after [limit]. Throws [DeviceCallError] when
/// the run cannot be started.
Future<Map<String, Object?>> runDevProactive(
  DevProactiveOwner owner,
  String action, {
  Duration poll = const Duration(seconds: 2),
  Duration limit = const Duration(seconds: 150),
}) async {
  final started = await owner.call('dev.proactive', {
    'action': action,
  }, timeout: const Duration(seconds: 15));
  final run = started is Map ? started['run'] : null;
  if (run is! String) throw const DeviceCallError('failed');
  final clock = Stopwatch()..start();
  while (clock.elapsed < limit) {
    await Future<void>.delayed(poll);
    final Object? status;
    try {
      status = await owner.call('dev.proactive', {
        'run': run,
      }, timeout: const Duration(seconds: 10));
    } on DeviceCallError catch (e) {
      // The run goes on over there; a lost answer is asked again.
      if (const {'timeout', 'disconnected', 'offline'}.contains(e.code)) {
        continue;
      }
      rethrow;
    }
    if (status is Map && status['state'] != 'running') {
      return status.cast<String, Object?>();
    }
  }
  return const {'state': 'timeout'};
}

/// What the tester reads about a finished run.
String devProactiveOutcome(
  Map<String, Object?> status,
  String Function(String zh, String en) t,
) {
  final note = status['note'];
  final sent = status['sent'] is int ? status['sent'] as int : 0;
  final items = status['items'] is int ? status['items'] as int : sent;
  final brief = status['brief'];
  switch (status['state']) {
    case 'timeout':
      return t('还在生成，稍后看主对话', 'Still running; check the main chat later');
    case 'failed':
      return note == 'discovery_disabled'
          ? t('主动发现已关闭，没有生成', 'Proactive discovery is off; nothing ran')
          : t('生成失败：$note', 'Failed: $note');
  }
  final briefText = brief is String && brief != 'success'
      ? t('；简报没写出（$brief）', '; brief not written ($brief)')
      : '';
  if (sent > 0) {
    return t(
          '已送达 $sent 条${items > sent ? '（覆盖 $items 项）' : ''}，同步到这台后出现在主对话',
          'Delivered $sent${items > sent ? ' (covering $items)' : ''}; it appears in the main chat once synced',
        ) +
        briefText;
  }
  final why = switch (note) {
    'nothing_found' => t('这次没发现值得说的事', 'Nothing worth saying was found'),
    'nothing_unsaid' => t('发现的事都已说过', 'Everything found was already said'),
    _ => t('这个时段没有待说的内容', 'Nothing was waiting for this slot'),
  };
  return '$why$briefText';
}

String _callFailure(
  String code,
  String owner,
  String Function(String zh, String en) t,
) => switch (code) {
  'unknown_method' || 'bad_method' => t(
    '$owner 没开开发开关（需以 NEARSIDE_DEV_PROACTIVE=1 启动；App 关掉后由后台接管时不带这个开关）',
    '$owner is not in development mode (start it with NEARSIDE_DEV_PROACTIVE=1; the background service that takes over when the app is closed does not carry it)',
  ),
  'not_background_owner' => t(
    '$owner 现在不负责后台工作，没有生成（主动消息只由 owner 设备生成；可在设置里把后台工作交给它）',
    '$owner does not own background work now, so nothing ran (only the owner writes proactive messages; hand background work to it in Settings)',
  ),
  'offline' => t('$owner 不在线', '$owner is offline'),
  'unavailable' => t('$owner 暂时无法执行', '$owner can’t run it right now'),
  _ => t('请求 $owner 失败（$code）', 'Asking $owner failed ($code)'),
};

/// The developer page's "主动消息" section.
class DevProactiveSection extends StatefulWidget {
  const DevProactiveSection({super.key, required this.owner, required this.t});

  /// Null when no other device owns background work (not synced, or this
  /// phone owns it): nothing here can write these messages.
  final DevProactiveOwner? owner;
  final String Function(String zh, String en) t;

  @override
  State<DevProactiveSection> createState() => _DevProactiveSectionState();
}

class _DevProactiveSectionState extends State<DevProactiveSection> {
  final _running = <String>{};

  Future<void> _run(DevProactiveOwner owner, DevProactiveCase c) async {
    final t = widget.t;
    final messenger = ScaffoldMessenger.of(context);
    // Each notice replaces the last: the outcome does not queue behind "asked".
    void tell(String text) => messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
    setState(() => _running.add(c.action));
    try {
      tell(t('已请求 ${owner.name}：${c.zh}', 'Asked ${owner.name}: ${c.en}'));
      final status = await runDevProactive(owner, c.action);
      tell('${t(c.zh, c.en)} · ${devProactiveOutcome(status, t)}');
    } on DeviceCallError catch (e) {
      tell(_callFailure(e.code, owner.name, t));
    } catch (e) {
      tell(t('请求失败：$e', 'Request failed: $e'));
    } finally {
      if (mounted) setState(() => _running.remove(c.action));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.t, owner = widget.owner;
    final style = TextStyle(color: Nova.tertiary, fontSize: 12);
    return NovaSection(
      header: t('主动消息', 'Proactive messages'),
      children: [
        if (owner == null)
          NovaTile(
            key: const ValueKey('dev-proactive-no-owner'),
            title: t('没有可请求的电脑', 'No computer to ask'),
            subtitle: Text(
              t(
                '主动消息、时段汇总和早晚报只由共享空间里负责后台工作的电脑生成；这台手机未同步或自己负责后台',
                'Proactive messages, digests and briefs are written only by the computer that owns the shared Space’s background work; this phone is not synced or owns it itself',
              ),
              style: style,
            ),
          )
        else
          for (final c in devProactiveCases)
            NovaTile(
              key: ValueKey('dev-proactive-${c.action}'),
              title: t(c.zh, c.en),
              subtitle: Text(
                _running.contains(c.action)
                    ? t('${owner.name} 正在生成…', '${owner.name} is writing…')
                    : t(
                        '由 ${owner.name} 走正式链路生成并送达，跳过时间、静默时段和每日上限',
                        'Written and delivered by ${owner.name} through the real path, skipping time, quiet hours and the daily cap',
                      ),
                style: style,
              ),
              onTap: _running.contains(c.action)
                  ? null
                  : () => unawaited(_run(owner, c)),
            ),
      ],
    );
  }
}
