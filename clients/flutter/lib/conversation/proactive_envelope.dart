// The envelope every non-user-initiated assistant message carries
// (`message['proactive']`). Shape and limits match the runtime's schema:
// no extra fields anywhere.

const _kinds = {
  'task_result',
  'task_outcome',
  'task_progress',
  'attention',
  'brief',
  'suggestion',
  'news',
  'checkin',
};
const _urgencies = {'low', 'normal', 'high'};
const _actionTypes = {'open', 'continue', 'snooze', 'dismiss'};

/// Source type → (zh, en) name.
const _sourceNames = <String, (String, String)>{
  'schedule': ('定时任务', 'Schedule'),
  'task': ('任务', 'Task'),
  'orchestration': ('编排', 'Orchestration'),
  'space_task': ('空间任务', 'Space task'),
  'call': ('通话', 'Call'),
  'goal': ('目标', 'Goal'),
  'conversation': ('对话', 'Conversation'),
  'memory': ('记忆', 'Memory'),
  'file': ('文件', 'File'),
  'mail': ('邮件', 'Mail'),
  'calendar': ('日历', 'Calendar'),
  'im': ('消息', 'Message'),
  'news': ('资讯', 'News'),
  'deadline': ('到期事项', 'Due'),
  'weather': ('天气', 'Weather'),
};

bool _hasOnly(Map m, Set<String> keys) => m.keys.every(keys.contains);

bool _text(Object? v, int max, {int min = 0}) =>
    v is String && v.length >= min && v.length <= max;

bool validProactiveEnvelope(Object? value) {
  if (value is! Map) return false;
  if (!_hasOnly(value, {
    'v',
    'kind',
    'source',
    'admission',
    'urgency',
    'why_now',
    'evidence_refs',
    'actions',
    'group',
  })) {
    return false;
  }
  // JSON numbers: 1.0 and 1e0 are 1 too.
  final v = value['v'];
  if (v is! num || v != 1) return false;
  if (!_kinds.contains(value['kind'])) return false;
  final source = value['source'];
  if (source is! Map ||
      !_hasOnly(source, {'type', 'id', 'title'}) ||
      !_sourceNames.containsKey(source['type']) ||
      !_text(source['id'], 512, min: 1) ||
      (source.containsKey('title') && !_text(source['title'], 120))) {
    return false;
  }
  if (value['admission'] != 'gated' && value['admission'] != 'exempt') {
    return false;
  }
  if (!_urgencies.contains(value['urgency'])) return false;
  if (value.containsKey('why_now') && !_text(value['why_now'], 200)) {
    return false;
  }
  if (value.containsKey('evidence_refs')) {
    final refs = value['evidence_refs'];
    if (refs is! List ||
        refs.length > 16 ||
        !refs.every((r) => _text(r, 512))) {
      return false;
    }
  }
  if (value.containsKey('actions')) {
    final actions = value['actions'];
    if (actions is! List ||
        actions.length > 4 ||
        !actions.every(
          (a) =>
              a is Map &&
              _hasOnly(a, {'type', 'label'}) &&
              _actionTypes.contains(a['type']) &&
              (!a.containsKey('label') || _text(a['label'], 80)),
        )) {
      return false;
    }
  }
  if (value.containsKey('group') && !_text(value['group'], 128, min: 1)) {
    return false;
  }
  return true;
}

/// One short line naming where a proactive message came from, e.g.
/// 「定时任务：晨报」. A trailing aside in brackets is left to the message.
String proactiveSourceLabel(Map envelope, String language) {
  final source = envelope['source'] as Map;
  final names = _sourceNames[source['type']]!;
  final zh = language == 'zh';
  final name = zh ? names.$1 : names.$2;
  final title = source['title'] is String
      ? shortSourceTitle(source['title'] as String)
      : '';
  return title.isEmpty ? name : (zh ? '$name：$title' : '$name: $title');
}

/// [title] without a trailing bracketed aside: 「每天 7:30 的英语小课（3 个地道
/// 表达）」 → 「每天 7:30 的英语小课」. A title that is all aside stays whole.
String shortSourceTitle(String title) {
  final trimmed = title.trim();
  final cut = trimmed.replaceFirst(RegExp(r'\s*[（(][^（）()]*[）)]?\s*$'), '');
  return cut.isEmpty ? trimmed : cut;
}
