import 'package:flutter/material.dart';

import '../agent_core/schedule_tools.dart' show scheduleWhen;
import '../connectors/notion/notion_connector.dart' show notionPageId;

/// A write to the user's GitHub or Notion, put in words for the confirm
/// card: what happens where, the full text that will be sent, and the verb
/// on the button. Where it goes is always taken from the arguments that
/// will run, never from a label the model chose; [pageTitle] is the title
/// Notion itself gave that page, shown with the id it belongs to.
///
/// [clipAt] is where the card cuts a text longer than [connectorPreviewLimit]
/// (null when nothing is cut); [preview] always holds the whole text, which is
/// what will be sent. [warning] is an extra line above the text.
typedef ConnectorApproval = ({
  String title,
  String preview,
  String verb,
  int? clipAt,
  String? warning,
});

const connectorPreviewLimit = 4000;

ConnectorApproval? connectorApproval(
  String tool,
  Map<String, dynamic> args,
  String language, {
  String? pageTitle,
  bool priorUnknown = false,
  Map<String, dynamic>? schedule,
}) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  String s(String key) {
    final value = args[key];
    return value is String ? value.trim() : '';
  }

  // A page by the name Notion gave it, with the id it belongs to; the raw
  // text only when no title came.
  String page(String raw) => pageTitle == null || pageTitle.isEmpty
      ? (notionPageId(raw) ?? raw)
      : t(
          '「$pageTitle」(${notionPageId(raw) ?? raw})',
          '“$pageTitle” (${notionPageId(raw) ?? raw})',
        );

  // [lead] lines, then the long text last; the card shows the first
  // [connectorPreviewLimit] characters of it and offers the rest.
  ConnectorApproval card(
    String title,
    List<String> lead,
    String long,
    String verb,
    String service,
  ) {
    final head = lead.join('\n\n');
    final preview = long.isEmpty
        ? head
        : head.isEmpty
        ? long
        : '$head\n\n$long';
    return (
      title: title,
      preview: preview,
      verb: verb,
      clipAt: long.length > connectorPreviewLimit
          ? preview.length - long.length + connectorPreviewLimit
          : null,
      warning: priorUnknown
          ? t(
              '上次可能已经发出了，建议先去 $service 看一眼再确认。',
              'The last attempt may already have gone through. Check $service before confirming.',
            )
          : null,
    );
  }

  return switch (tool) {
    'github.create_issue' => card(
      t('在 ${s('repo')} 新建 issue？', 'Open an issue in ${s('repo')}?'),
      [s('title')],
      s('body'),
      t('新建', 'Open'),
      'GitHub',
    ),
    'github.comment' => card(
      t('在 ${s('target')} 发表评论？', 'Comment on ${s('target')}?'),
      const [],
      s('body'),
      t('评论', 'Comment'),
      'GitHub',
    ),
    'notion.append' => card(
      t('追加到这个 Notion 页面？', 'Add to this Notion page?'),
      [t('页面：${page(s('page'))}', 'Page: ${page(s('page'))}')],
      s('content'),
      t('追加', 'Add'),
      'Notion',
    ),
    'notion.create_page' => card(
      t(
        '在 Notion 新建页面「${s('title')}」？',
        'Create the Notion page “${s('title')}”?',
      ),
      [
        if (s('parent').isEmpty)
          t('位置：你的私人页面', 'Where: your private pages')
        else if (notionPageId(s('parent')) == null)
          // The call will create a draft; the card must not name a parent.
          t(
            '位置：私人草稿（没找到你说的父页面）',
            'Where: private draft (couldn’t find that parent page)',
          )
        else
          t('放在：${page(s('parent'))}', 'Under: ${page(s('parent'))}'),
      ],
      s('content'),
      t('新建', 'Create'),
      'Notion',
    ),
    'calendar.save' => card(
      s('op') == 'update'
          ? t('修改日历里的这个日程？', 'Change this calendar event?')
          : t('添加到日历：「${s('title')}」？', 'Add “${s('title')}” to Calendar?'),
      [
        // An update names its target and shows each field it changes,
        // including the ones it clears.
        if (s('op') == 'update') t('日程编号：${s('id')}', 'Event ID: ${s('id')}'),
        if (s('op') == 'update' && args.containsKey('title'))
          t('标题改为：${s('title')}', 'New title: ${s('title')}'),
        if (s('calendar_id').isNotEmpty)
          t('日历编号：${s('calendar_id')}', 'Calendar ID: ${s('calendar_id')}'),
        if (args.containsKey('start') && args.containsKey('end'))
          t(
            '时间：${_when(args['start'], args['end'], language) ?? '${s('start')} – ${s('end')}'}',
            'When: ${_when(args['start'], args['end'], language) ?? '${s('start')} – ${s('end')}'}',
          )
        else ...[
          if (args.containsKey('start'))
            t(
              '开始改为：${_when(args['start'], null, language) ?? s('start')}',
              'New start: ${_when(args['start'], null, language) ?? s('start')}',
            ),
          if (args.containsKey('end'))
            t(
              '结束改为：${_when(args['end'], null, language) ?? s('end')}',
              'New end: ${_when(args['end'], null, language) ?? s('end')}',
            ),
        ],
        if (args.containsKey('location'))
          s('location').isEmpty
              ? t('清除地点', 'Remove the place')
              : t('地点：${s('location')}', 'Where: ${s('location')}'),
        if (args['alarm_minutes'] case final int minutes)
          minutes == 0
              ? t('提醒：开始时', 'Alert: at start')
              : t('提醒：提前 $minutes 分钟', 'Alert: $minutes min before'),
        if (args.containsKey('note') && s('note').isEmpty)
          t('清除备注', 'Remove the note'),
      ],
      s('note'),
      s('op') == 'update' ? t('修改', 'Change') : t('添加', 'Add'),
      t('日历', 'Calendar'),
    ),
    // Runs later without the user, so the card says when, what it may
    // reach and what it may change, from the arguments that will be saved.
    'schedule.create' => card(
      t('新建定时任务「${s('title')}」？', 'Schedule “${s('title')}”?'),
      [
        t(
          '时间：${scheduleWhen(args, language)}',
          'When: ${scheduleWhen(args, language)}',
        ),
        t(
          '会用到：${[if (args['life'] == true) '本机事项', if (args['web'] == true) '网页', if (args['workspace'] == true) '工作区文件与命令'].join('、').ifEmpty('只用对话模型')}',
          'Uses: ${[if (args['life'] == true) 'your items', if (args['web'] == true) 'web pages', if (args['workspace'] == true) 'workspace files and commands'].join(', ').ifEmpty('the model only')}',
        ),
        args['permission'] == 'confirm'
            ? t('要改动什么时，每次先问你', 'Asks you before changing anything')
            : t('只读，不会改动任何东西', 'Read only; changes nothing'),
        t('每次要做：', 'Each time:'),
      ],
      s('goal'),
      t('允许', 'Allow'),
      '',
    ),
    // The rule the id names, read from the phone, never the model's words;
    // two rules may share a title, so the time and task are shown too.
    'schedule.delete' when schedule != null => card(
      t('删除定时任务「${schedule['title']}」？', 'Delete “${schedule['title']}”?'),
      [
        _scheduleLine(schedule, language),
        t(
          '它的运行记录和结果也会一起删除，无法恢复。',
          'Its runs and results go too. This can’t be undone.',
        ),
      ],
      '${schedule['goal'] ?? ''}',
      t('删除', 'Delete'),
      '',
    ),
    'schedule.set_enabled' when schedule != null => card(
      t('恢复定时任务「${schedule['title']}」？', 'Resume “${schedule['title']}”?'),
      [
        _scheduleLine(schedule, language),
        switch (schedule['permission']) {
          'auto' => t(
            '会直接执行，不再询问（修改事项、写文件、运行命令）',
            'Runs without asking (changes items, writes files, runs commands)',
          ),
          'confirm' => t('要改动什么时，每次先问你', 'Asks you before changing anything'),
          _ => t('只读，不会改动任何东西', 'Read only; changes nothing'),
        },
      ],
      '${schedule['goal'] ?? ''}',
      t('恢复', 'Resume'),
      '',
    ),
    _ => null,
  };
}

String _scheduleLine(Map<String, dynamic> schedule, String language) {
  final rule = schedule['rule'] is Map ? schedule['rule'] as Map : const {};
  final when = scheduleWhen(rule, language);
  return language == 'zh' ? '时间：$when' : 'When: $when';
}

/// "11月28日 15:00–16:00" in the phone's time zone, or null when unreadable.
String? _when(Object? start, Object? end, String language) {
  final from = start is String ? DateTime.tryParse(start)?.toLocal() : null;
  if (from == null) return null;
  final to = end is String ? DateTime.tryParse(end)?.toLocal() : null;
  String two(int value) => value.toString().padLeft(2, '0');
  String clock(DateTime d) => '${two(d.hour)}:${two(d.minute)}';
  final day = language == 'zh'
      ? '${from.month}月${from.day}日'
      : '${from.year}-${two(from.month)}-${two(from.day)}';
  if (to == null) return '$day ${clock(from)}';
  final sameDay =
      to.year == from.year && to.month == from.month && to.day == from.day;
  return sameDay
      ? '$day ${clock(from)}–${clock(to)}'
      : '$day ${clock(from)} – ${_when(end, null, language)}';
}

/// The text a write will send, cut at [ConnectorApproval.clipAt] with a
/// tappable line for the rest.
class ConnectorPreviewText extends StatefulWidget {
  const ConnectorPreviewText({
    super.key,
    required this.card,
    required this.language,
  });
  final ConnectorApproval card;
  final String language;

  @override
  State<ConnectorPreviewText> createState() => _ConnectorPreviewTextState();
}

class _ConnectorPreviewTextState extends State<ConnectorPreviewText> {
  var _all = false;

  @override
  Widget build(BuildContext context) {
    final card = widget.card, clip = card.clipAt;
    final cut = clip != null && !_all;
    final hidden = clip == null ? 0 : card.preview.length - clip;
    final zh = widget.language == 'zh';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(cut ? card.preview.substring(0, clip) : card.preview),
        if (cut)
          InkWell(
            key: const ValueKey('approval.more'),
            onTap: () => setState(() => _all = true),
            child: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                zh
                    ? '还有 $hidden 字未显示，点开看全文'
                    : '$hidden more characters not shown — tap to see all',
                style: TextStyle(color: Theme.of(context).colorScheme.primary),
              ),
            ),
          ),
      ],
    );
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}
