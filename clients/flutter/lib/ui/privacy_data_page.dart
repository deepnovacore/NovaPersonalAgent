import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../telemetry/telemetry.dart';
import 'components.dart';
import 'motion.dart';
import 'theme.dart';
import 'usage_page.dart';

// 设置 › 隐私与数据, what it sends, and the one-time question.

const telemetryDocsUrl =
    'https://github.com/deepnovacore/NovaPersonalAgent/blob/main/docs/telemetry.md';

Future<void> openPrivacyData(
  BuildContext context, {
  required String language,
  Telemetry? telemetry,
}) => Navigator.of(context).push<void>(
  novaRoute(
    (_) => PrivacyDataPage(
      telemetry: telemetry ?? Telemetry.instance,
      language: language,
    ),
  ),
);

Future<void> _openContent(
  BuildContext context,
  Telemetry telemetry,
  String language, {
  bool asking = false,
}) => Navigator.of(context).push<void>(
  novaRoute(
    (_) => TelemetryContentPage(
      telemetry: telemetry,
      language: language,
      asking: asking,
    ),
  ),
);

class PrivacyDataPage extends StatelessWidget {
  const PrivacyDataPage({
    super.key,
    required this.telemetry,
    required this.language,
  });
  final Telemetry telemetry;
  final String language;

  String _t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) => NovaPage(
    title: _t('隐私与数据', 'Privacy and data'),
    body: ListenableBuilder(
      listenable: telemetry,
      builder: (context, _) {
        final live = telemetry.configured && telemetry.opened;
        return ListView(
          padding: const EdgeInsets.only(top: 12),
          children: [
            NovaSection(
              header: _t('发送给 NearSide', 'Sent to NearSide'),
              surface: Nova.sheetCell,
              footer: live
                  ? _t(
                      '活跃信号每天发一次，只含随机编号、版本和平台。使用统计只含次数、分类和耗时分档，从不包含对话、记忆、文件或任何你写的文字。',
                      'The active signal is sent once a day with only a random '
                          'ID, the version and the platform. Usage stats hold '
                          'only counts, categories and timing ranges, never '
                          'conversations, memory, files or anything you wrote.',
                    )
                  : _t(
                      '这个版本没有配置统计地址，不会发送任何内容。',
                      'This build has no statistics address and sends nothing.',
                    ),
              children: [
                NovaSwitchRow(
                  key: const ValueKey('privacy.active'),
                  title: _t('每日活跃信号', 'Daily active signal'),
                  surface: Nova.sheetCell,
                  value: live && telemetry.dailyActive,
                  onChanged: live ? telemetry.setDailyActive : null,
                ),
                NovaSwitchRow(
                  key: const ValueKey('privacy.usage'),
                  title: _t('使用统计与错误报告', 'Usage stats and error reports'),
                  surface: Nova.sheetCell,
                  value: live && telemetry.usage,
                  onChanged: live ? telemetry.setUsage : null,
                ),
              ],
            ),
            NovaSection(
              header: _t('用量记录', 'Usage records'),
              surface: Nova.sheetCell,
              footer: _t(
                '用自己的 Key 调用模型和语音服务的记录。最近 3 个月的每月汇总会同步给 Space 中的设备：按服务商、模型和功能（对话、通话、听写与朗读等）分开的费用（人民币、美元分开）、调用次数和未定价次数，自定义服务以其主机名标出。不含对话内容，每次调用的明细只存在这台手机上。',
                'Calls made with your own keys. Monthly totals for the last 3 '
                    'months are synced to the devices in your Space: cost (yuan '
                    'and dollars apart), number of calls and unpriced calls, '
                    'by provider, model and feature (chat, calls, dictation '
                    'and read aloud, and so on); a custom service is named by '
                    'its host name. No conversation content; the details of '
                    'each call stay on this phone.',
              ),
              children: [
                NovaTile(
                  key: const ValueKey('privacy.usageExport'),
                  title: _t('导出用量记录', 'Export usage records'),
                  subtitle: Text(_t('CSV，近 12 个月', 'CSV, last 12 months')),
                  surface: Nova.sheetCell,
                  trailing: const Icon(CupertinoIcons.chevron_right, size: 16),
                  onTap: () =>
                      unawaited(exportUsage(context, language: language)),
                ),
                NovaTile(
                  key: const ValueKey('privacy.usageClear'),
                  title: _t('清空用量记录', 'Clear usage records'),
                  destructive: true,
                  surface: Nova.sheetCell,
                  onTap: () =>
                      unawaited(clearUsage(context, language: language)),
                ),
              ],
            ),
            NovaSection(
              surface: Nova.sheetCell,
              infoLabel: _t('说明', 'Explain'),
              footer: _t(
                'NearSide 开源，发送哪些字段、怎么脱敏都可以在代码里查到。自己编译的版本不会发送任何统计。',
                'NearSide is open source: every field sent, and how it is '
                    'stripped, is in the code. Builds you compile yourself send '
                    'no statistics.',
              ),
              children: [
                NovaTile(
                  key: const ValueKey('privacy.content'),
                  title: _t('查看发送内容', 'What is sent'),
                  surface: Nova.sheetCell,
                  trailing: const Icon(CupertinoIcons.chevron_right, size: 16),
                  onTap: () => _openContent(context, telemetry, language),
                ),
                NovaTile(
                  title: _t('字段说明', 'Field reference'),
                  surface: Nova.sheetCell,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'GitHub',
                        style: TextStyle(color: Nova.secondary, fontSize: 15),
                      ),
                      const SizedBox(width: 6),
                      Icon(
                        LucideIcons.arrowUpRight,
                        size: 16,
                        color: Nova.secondary,
                      ),
                    ],
                  ),
                  onTap: () => unawaited(
                    launchUrl(
                      Uri.parse(telemetryDocsUrl),
                      mode: LaunchMode.externalApplication,
                    ),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    ),
  );
}

/// The exact JSON: today's pending body, or the last one the server took.
class TelemetryContentPage extends StatefulWidget {
  const TelemetryContentPage({
    super.key,
    required this.telemetry,
    required this.language,
    this.asking = false,
  });
  final Telemetry telemetry;
  final String language;

  /// Opened from the first ask: shows what turning statistics on sends.
  final bool asking;
  @override
  State<TelemetryContentPage> createState() => _TelemetryContentPageState();
}

class _TelemetryContentPageState extends State<TelemetryContentPage> {
  var _sent = false;
  String _t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.telemetry,
    builder: (context, _) {
      final body = _sent
          ? widget.telemetry.lastSent
          : widget.telemetry.preview(asking: widget.asking);
      return NovaPage(
        title: _t('发送内容', 'What is sent'),
        actions: [
          if (body != null)
            TextButton(
              onPressed: () =>
                  unawaited(Clipboard.setData(ClipboardData(text: body))),
              child: Text(_t('拷贝', 'Copy')),
            ),
        ],
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            CupertinoSlidingSegmentedControl<bool>(
              groupValue: _sent,
              onValueChanged: (v) => setState(() => _sent = v ?? false),
              children: {
                false: Text(_t('今天待发', 'Pending today')),
                true: Text(_t('上次已发', 'Last sent')),
              },
            ),
            const SizedBox(height: 12),
            DecoratedBox(
              decoration: BoxDecoration(
                color: Nova.sheetCell,
                borderRadius: BorderRadius.circular(NovaRadius.panel),
              ),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: SelectableText(
                  body ??
                      (_sent
                          ? _t('还没有发送过。', 'Nothing sent yet.')
                          : _t('目前不发送任何内容。', 'Nothing is being sent.')),
                  key: const ValueKey('telemetry.body'),
                  style: TextStyle(
                    fontFamily: 'Menlo',
                    fontFamilyFallback: const ['monospace', 'Courier'],
                    fontSize: 12.5,
                    height: 1.5,
                    color: Nova.text,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
              child: Text(
                _t(
                  '每天发送一次，网络不通就留到第二天，最多保留 3 天。',
                  'Sent once a day. If the network is down it waits for the '
                      'next day, for up to 3 days.',
                ),
                style: NovaText.caption,
              ),
            ),
          ],
        ),
      );
    },
  );
}

/// The one-time question. Closing it without a choice is a no.
Future<void> askTelemetryOnce(
  BuildContext context, {
  required String language,
  Telemetry? telemetry,
}) async {
  final t = telemetry ?? Telemetry.instance;
  if (!t.shouldAsk) return;
  final yes = await showNovaSheet<bool>(
    context,
    isScrollControlled: true,
    builder: (sheet) => _TelemetryAsk(telemetry: t, language: language),
  );
  if (yes == true) {
    await t.setUsage(true);
  } else {
    await t.markAsked();
  }
}

class _TelemetryAsk extends StatelessWidget {
  const _TelemetryAsk({required this.telemetry, required this.language});
  final Telemetry telemetry;
  final String language;
  String _t(String zh, String en) => language == 'zh' ? zh : en;

  Widget _point(IconData icon, Color color, String text) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 10),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 10),
        Expanded(child: Text(text, style: NovaText.body)),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Nova.wash,
                borderRadius: BorderRadius.circular(15),
              ),
              child: SizedBox(
                width: 52,
                height: 52,
                child: Icon(LucideIcons.heart, size: 24, color: Nova.accent),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            _t('帮 NearSide 变得更好？', 'Help improve NearSide?'),
            style: NovaText.title,
          ),
          const SizedBox(height: 8),
          Text(
            _t(
              '发送匿名的使用统计和错误类型，帮我们找到 bug、决定先做什么。',
              'Send anonymous usage stats and error types, so we can find bugs '
                  'and decide what to work on.',
            ),
            style: NovaText.caption,
          ),
          const SizedBox(height: 14),
          DecoratedBox(
            decoration: BoxDecoration(
              color: Nova.sheetCell,
              borderRadius: BorderRadius.circular(NovaRadius.panel),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
              child: Column(
                children: [
                  _point(
                    LucideIcons.check,
                    Nova.ok,
                    _t(
                      '功能用了几次、哪里出错、响应快不快',
                      'How often features are used, what fails, how fast '
                          'replies come',
                    ),
                  ),
                  Divider(height: 1, color: Nova.separator),
                  _point(
                    LucideIcons.x,
                    Nova.red,
                    _t(
                      '对话、记忆、文件、照片、联系人，或任何你写的文字',
                      'Conversations, memory, files, photos, contacts, or '
                          'anything you wrote',
                    ),
                  ),
                ],
              ),
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const ValueKey('telemetry.ask.content'),
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
              onPressed: () =>
                  _openContent(context, telemetry, language, asking: true),
              child: Text(_t('看看具体发什么 ›', 'See exactly what is sent ›')),
            ),
          ),
          const SizedBox(height: 4),
          FilledButton(
            key: const ValueKey('telemetry.ask.yes'),
            style: FilledButton.styleFrom(minimumSize: const Size(0, 50)),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(_t('发送使用统计', 'Share usage stats')),
          ),
          TextButton(
            key: const ValueKey('telemetry.ask.no'),
            style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(_t('不用了', 'No thanks')),
          ),
          Text(
            _t(
              '每天另有一次活跃信号，只含随机编号、版本和平台。\n两项都可在 设置 › 隐私与数据 中更改。',
              'A daily active signal is also sent, with only a random ID, the '
                  'version and the platform.\nChange either in Settings › '
                  'Privacy and data.',
            ),
            textAlign: TextAlign.center,
            style: NovaText.caption.copyWith(fontSize: 12),
          ),
        ],
      ),
    ),
  );
}
