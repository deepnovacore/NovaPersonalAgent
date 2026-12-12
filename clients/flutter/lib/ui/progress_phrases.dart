import '../context/profile_stage_events.dart';

/// What NearSide says while it organizes: a preset sentence per stage, filled
/// with the event's real fields. Null means the event has nothing worth
/// saying, and the line keeps its current sentence.
///
/// Only fields the data layer marks as safe are used: source display names,
/// counts, dates and labels that already passed validation.
String? progressPhrase(ProfileStageEvent event, String language) {
  final zh = language == 'zh';
  final source = event.source?.trim() ?? '';
  final count = event.count, done = event.done, total = event.total;
  final labels = [
    for (final label in event.labels)
      if (label.trim().isNotEmpty) _short(label.trim()),
  ];
  switch (event.stage) {
    // Reading a source.
    case 'reading':
      if (source.isEmpty) return null;
      if (count != null && count > 0) {
        return zh
            ? '在翻$source，有 $count 条'
            : 'Going through $source: $count ${count == 1 ? 'item' : 'items'}';
      }
      return zh ? '正在看你的$source…' : 'Looking at your $source…';
    case 'host_cards':
      if (source.isEmpty) return null;
      if (count == null || count <= 0) {
        return zh ? '$source里的事先放上来了' : 'Added what $source has first';
      }
      return zh
          ? '$source里有 $count 件事，先放上来了'
          : '$count ${count == 1 ? 'thing' : 'things'} from $source, added first';

    // Drawing out what matters.
    case 'observing':
      if (done == null || total == null || total <= 0) return null;
      return zh ? '读完 $done/$total 段' : 'Read $done of $total parts';
    case 'profile_items':
      if (labels.isNotEmpty) {
        final shown = labels.take(2);
        return zh
            ? '记下了${shown.map((label) => '「$label」').join()}'
            : 'Noted ${shown.map((label) => '“$label”').join(', ')}';
      }
      if (count == null || count <= 0) return null;
      return zh
          ? '记下了 $count 条'
          : 'Noted $count ${count == 1 ? 'thing' : 'things'}';
    case 'profile_compacting':
      return zh ? '在把这些理一理…' : 'Tidying this up…';

    // Writing the timeline.
    case 'timeline_selecting':
      return zh ? '在挑值得放进时间线的事…' : 'Picking what belongs on the timeline…';
    case 'timeline_writing':
      // done/total count batches of cards, not single cards.
      if (done != null && total != null && total > 1) {
        return zh
            ? '在把第 ${done + 1}/$total 批事排进时间线…'
            : 'Placing part ${done + 1} of $total on the timeline…';
      }
      return zh ? '在把这些事排进时间线…' : 'Placing these on the timeline…';
    case 'timeline_card':
      if (labels.isEmpty) return null;
      final day = _day(event.date, zh);
      if (day != null) {
        return zh ? '$day：${labels.first}' : '$day: ${labels.first}';
      }
      return zh ? '排好了：${labels.first}' : 'Placed: ${labels.first}';
    case 'timeline_reviewing':
      return zh ? '快好了，再核对一下日期' : 'Almost done, checking the dates';

    // Tagging the photo library on this phone.
    case 'indexing':
      final day = _day(event.date, zh);
      if (day == null) return zh ? '在看你的照片…' : 'Looking through your photos…';
      if (count == null || count <= 0) {
        return zh ? '翻到 $day' : 'Up to $day';
      }
      return zh
          ? '翻到 $day，那天拍了 $count 张'
          : 'Up to $day: $count ${count == 1 ? 'photo' : 'photos'} that day';
  }
  return null;
}

/// What the line says when no stage event applies.
enum ProgressState {
  /// A round started and no event arrived yet.
  starting,

  /// The previous round ended and the next one has not started yet.
  later,

  /// The user paused organizing.
  paused,

  /// The round failed; the system tries again later.
  unfinished,
}

String progressStatePhrase(ProgressState state, String language) {
  final zh = language == 'zh';
  return switch (state) {
    ProgressState.starting => zh ? '正在整理你的近况…' : 'Catching up on what’s new…',
    ProgressState.later => zh ? '稍后接着整理' : 'Will pick this up again shortly',
    ProgressState.paused => zh ? '已暂停整理' : 'Organizing is paused',
    ProgressState.unfinished =>
      zh
          ? '这次没整理完，下次打开接着来'
          : 'Didn’t finish this time. I’ll pick it up next time',
  };
}

/// What the line says after a failed round with diagnostic [code]: the
/// cause the user can act on or wait out, else the plain "unfinished".
String failedRoundPhrase(String? code, String language) {
  final zh = language == 'zh';
  return switch (failedRoundCause(code)) {
    FailedRoundCause.quota =>
      zh
          ? '模型额度或调用频率到上限了，稍后自动再试'
          : 'The model hit its quota or rate limit. I’ll try again later',
    FailedRoundCause.auth =>
      zh
          ? '模型的 Key 被拒绝了，去设置里检查一下'
          : 'The model key was refused. Check it in Settings',
    FailedRoundCause.network =>
      zh
          ? '网络不稳或模型响应太慢，稍后自动再试'
          : 'The network or model was too slow. I’ll try again later',
    FailedRoundCause.other => progressStatePhrase(
      ProgressState.unfinished,
      language,
    ),
  };
}

/// Why automatic retries stopped after repeated failures with [code], for a
/// cause the user can act on; null when there is nothing specific to say.
/// Unlike [failedRoundPhrase] nothing retries by itself here.
String? stoppedCausePhrase(String? code, String language) {
  final zh = language == 'zh';
  return switch (failedRoundCause(code)) {
    FailedRoundCause.quota =>
      zh
          ? '模型额度或调用频率到上限了，稍后点重试。'
          : 'The model hit its quota or rate limit. Tap Retry later.',
    FailedRoundCause.auth =>
      zh
          ? '模型的 Key 被拒绝了，去设置里检查一下。'
          : 'The model key was refused. Check it in Settings.',
    FailedRoundCause.network =>
      zh
          ? '网络不稳或模型响应太慢，稍后点重试。'
          : 'The network or model was too slow. Tap Retry later.',
    FailedRoundCause.other => null,
  };
}

enum FailedRoundCause { quota, auth, network, other }

FailedRoundCause failedRoundCause(String? code) => switch (code) {
  'model_http_429' ||
  'model_http_402' ||
  'insufficient_quota' ||
  'rate_limit_exceeded' ||
  'kimi_code_plan_required' => FailedRoundCause.quota,
  'model_http_401' ||
  'model_http_403' ||
  'invalid_api_key' => FailedRoundCause.auth,
  'model_timeout' ||
  'model_request_failed' ||
  'model_stream_interrupted' ||
  'profile_deadline' => FailedRoundCause.network,
  _ => FailedRoundCause.other,
};

const _labelChars = 12;

String _short(String label) {
  final chars = label.runes.toList();
  return chars.length <= _labelChars
      ? label
      : '${String.fromCharCodes(chars.take(_labelChars))}…';
}

const _monthsEn = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

String? _day(String? value, bool zh) {
  if (value == null || !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) {
    return null;
  }
  final date = DateTime.tryParse(value);
  if (date == null) return null;
  return zh
      ? '${date.month}月${date.day}日'
      : '${_monthsEn[date.month - 1]} ${date.day}';
}
