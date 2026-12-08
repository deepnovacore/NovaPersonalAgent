import 'space_task_runner.dart' show DelegateTarget;

// "@设备名 做某事" in a chat: a message that opens with another Space device's
// name is handed to that device as a delegated task (15 §P4) without asking
// the model to pick it. Mirrors runtime/src/personal-agent/device-mention.ts.

typedef DeviceMention = ({DelegateTarget target, String goal});

final _separator = RegExp(r'^[\s,，:：、]');
final _leading = RegExp(r'^[\s,，:：、]+');
final _cjk = RegExp(r'[㐀-鿿]');

bool _opensWithAt(String text) => text.startsWith('@') || text.startsWith('＠');

/// The device [text] opens with ("@Name" or "＠Name", longest name first, any
/// case) and the rest as the goal; null for an ordinary message.
DeviceMention? parseDeviceMention(String text, List<DelegateTarget> targets) {
  final trimmed = text.trimLeft();
  if (!_opensWithAt(trimmed)) return null;
  final body = trimmed.substring(1);
  final sorted = [
    for (final t in targets)
      if (t.name.trim().isNotEmpty) t,
  ]..sort((a, b) => b.name.length.compareTo(a.name.length));
  for (final target in sorted) {
    // Compared on the typed text's own slice: lower-casing can change a
    // string's length (İ), so a lower-cased length never cuts the original.
    final length = target.name.length;
    if (body.length < length ||
        body.substring(0, length).toLowerCase() != target.name.toLowerCase()) {
      continue;
    }
    final rest = body.substring(length);
    if (rest.isNotEmpty && !_separator.hasMatch(rest)) continue;
    final goal = rest.replaceFirst(_leading, '').trim();
    return goal.isEmpty ? null : (target: target, goal: goal);
  }
  return null;
}

/// Devices to offer while the draft is still "@" plus the start of a name.
List<DelegateTarget> mentionCandidates(
  String draft,
  List<DelegateTarget> targets,
) {
  if (!_opensWithAt(draft) || draft.contains('\n')) return const [];
  final query = draft.substring(1).toLowerCase();
  // A whole name followed by a space has been chosen: the menu steps aside.
  final picked = query.trimRight();
  // Unless a longer name goes on with that space ("MacBook" then
  // "MacBook Pro").
  if (picked.length < query.length &&
      targets.any((t) => t.name.toLowerCase() == picked) &&
      !targets.any((t) => t.name.toLowerCase().startsWith(query))) {
    return const [];
  }
  return [
    for (final t in targets)
      if (t.name.isNotEmpty && t.name.toLowerCase().startsWith(query)) t,
  ];
}

String _clip(String text, int limit) {
  final runes = text.replaceAll(RegExp(r'\s+'), ' ').trim().runes.toList();
  return runes.length > limit
      ? '${String.fromCharCodes(runes.take(limit))}…'
      : String.fromCharCodes(runes);
}

/// The task's goal: the instruction, then the last few exchanges so "刚才那个"
/// still makes sense on the other device; at most 4000 characters.
String mentionGoal(String goal, List<({String role, String text})> history) {
  final zh = _cjk.hasMatch(goal);
  final recent = history.where((m) => m.text.trim().isNotEmpty).toList();
  final lines = [
    for (final m in recent.skip(recent.length > 6 ? recent.length - 6 : 0))
      '${m.role == 'user' ? (zh ? '用户' : 'User') : (zh ? '助手' : 'Assistant')}：${_clip(m.text, 300)}',
  ];
  final head = zh
      ? '\n\n对话背景（仅供参考）：\n'
      : '\n\nConversation so far (for reference only):\n';
  while (lines.isNotEmpty &&
      goal.length + head.length + lines.join('\n').length > 4000) {
    lines.removeAt(0);
  }
  if (lines.isEmpty) {
    return goal.length > 4000 ? goal.substring(0, 4000) : goal;
  }
  return '$goal$head${lines.join('\n')}';
}

/// The reply shown at once; the result arrives later in the same chat.
String mentionReply(String goal, String device, [String? error]) {
  final zh = _cjk.hasMatch(goal);
  if (error == null) {
    return zh
        ? '已交给 $device，做完后结果会回到这里。'
        : 'Handed to $device. The result will come back here when it’s done.';
  }
  return zh
      ? '没能交给 $device（$error），请稍后再试。'
      : 'Couldn’t hand this to $device ($error). Try again in a moment.';
}
