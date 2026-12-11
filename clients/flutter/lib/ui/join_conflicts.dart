import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ledger/join_merge.dart';
import '../ledger/primitives.dart' show equalJson;
import '../ledger/replay.dart' show Json;
import '../sync/space_logs.dart';
import 'join_settings.dart';
import 'motion.dart';
import 'nova_menu.dart';
import 'strings.dart';
import 'theme.dart';

// 11-sync-spec §10.1 (board join-conflicts, phone): joining a Space that
// already has content, every difference is asked once. No answer is
// preselected; Merge needs one for each. Same rules and options as the
// desktop's dialog.

/// One row of the sheet: a ledger conflict or a differing setting.
class JoinItem {
  const JoinItem({
    required this.key,
    required this.kind,
    required this.title,
    required this.space,
    required this.mine,
    required this.options,
    this.spaceMeta,
    this.mineMeta,
    this.spaceDetail,
    this.mineDetail,
  });

  /// The conflict key choices are returned under.
  final String key;

  /// diary, about, todos, ideas, goals, memory or setting.
  final String kind;
  final String title;

  /// What each side says; null where that side deleted it.
  final String? space, mine;
  final String? spaceMeta, mineMeta;

  /// What tells the sides apart besides the text (a status, a due date),
  /// shown under it; null where nothing else differs.
  final String? spaceDetail, mineDetail;
  final List<JoinSide> options;
}

/// The Space read before joining (11 §10.1, `SpaceSync.peekLedger`): the
/// ledger's engine file and state, and whether its genesis was there.
typedef JoinPeek = ({Json file, Json state, bool genesis});

/// What the join asks about: the ledger's conflicts and the differing
/// settings, as the sheet's rows.
typedef JoinReview = ({
  List<JoinConflict> conflicts,
  List<JoinSettingRow> settings,
  List<JoinItem> items,
});

/// 11 §10.1: the Space read shows no genesis (its content deleted from the
/// server) while this phone has something to merge: it can take nothing.
bool joinSpaceEmptied(JoinPeek peeked, Json? mine) =>
    !peeked.genesis && mine != null && hasJoinContent(mine);

/// 11 §10.1, 10.3: the differences to ask about once the Space is read; null
/// when they cannot be told yet, so nothing is decided: this phone has data
/// of its own but its state could not be read ([mine] null), or the Space
/// shows no genesis while this phone has something to merge (an empty read
/// would let it all through unasked).
JoinReview? joinReview({
  required JoinPeek peeked,
  required Json? mine,
  required bool hasContent,
  required Map<String, Object?> space,
  required Map<String, Object?> phone,
  required String language,
}) {
  if (hasContent && mine == null) return null;
  if (joinSpaceEmptied(peeked, mine)) return null;
  final conflicts = mine == null
      ? const <JoinConflict>[]
      : joinConflicts(peeked.state, mine);
  final settings = joinSettingDifferences(space, phone, language);
  return (
    conflicts: conflicts,
    settings: settings,
    items: joinItems(conflicts, settings, language),
  );
}

/// What recording the user's choices came to (11 §10.1).
enum JoinDecision {
  /// The plan is saved: the join is decided.
  saved,

  /// This phone changed since the Space was read: the differences were
  /// worked out again and some have no answer yet (the new list goes back to
  /// the user, the answers still valid kept).
  changed,

  /// The Space shows no genesis and this phone now has something to merge:
  /// it can take nothing.
  emptied,

  /// More than one merge op can carry (11 §1): choosing again cannot help.
  tooLarge,

  /// This phone's own state could not be read now: nothing is decided.
  unread,
}

/// Saves the decision beside the binding: the settings kept from this phone
/// (the push marker, always written so an older one cannot linger), then the
/// join plan, empty when nothing is merged. The plan is what marks the join
/// as decided ([LifeHost] drops a binding without one), so it goes last.
///
/// This phone may have written while the user chose: its state is read again
/// here ([readMine]) and the differences worked out again, as the desktop
/// does. When some have no valid answer the result is [JoinDecision.changed]
/// with the new review; nothing is saved then.
Future<({JoinDecision outcome, JoinReview? review})> recordJoinDecision(
  Directory directory, {
  required JoinPeek peeked,
  required FutureOr<Json?> Function() readMine,
  required Map<String, JoinSide> choices,
  required List<JoinSettingRow> settings,
  bool hasContent = false,
  String language = 'zh',
  String device = '',
  int? capacity,
}) async {
  final mine = await readMine();
  if (hasContent && mine == null) {
    return (outcome: JoinDecision.unread, review: null);
  }
  if (joinSpaceEmptied(peeked, mine)) {
    return (outcome: JoinDecision.emptied, review: null);
  }
  final conflicts = mine == null
      ? const <JoinConflict>[]
      : joinConflicts(peeked.state, mine);
  if (conflicts.any((c) => !c.options.contains(choices[c.key]))) {
    return (
      outcome: JoinDecision.changed,
      review: (
        conflicts: conflicts,
        settings: settings,
        items: joinItems(conflicts, settings, language),
      ),
    );
  }
  final plan = mine == null
      ? const JoinPlan(merge: null, forget: [], days: [])
      : joinPlan(peeked.state, mine, {
          for (final e in choices.entries)
            if (!e.key.startsWith('setting:')) e.key: e.value,
        });
  // 11 §1: a merge the ledger would refuse at write time is never saved.
  final merge = plan.merge;
  if (merge != null && mergeTooLarge(device, merge, capacity: capacity)) {
    return (outcome: JoinDecision.tooLarge, review: null);
  }
  SpaceLogs.useThisDeviceSettings(directory, [
    for (final row in settings)
      if (choices[row.key] == JoinSide.mine) ...row.keys,
  ]);
  await saveJoinPlan(directory, plan, peeked.file);
  return (outcome: JoinDecision.saved, review: null);
}

String _text(Object? value) => value is String ? value : '';

const _rows = ['todos', 'ideas', 'goals'];

/// The sheet's rows for [conflicts] and the differing [settings].
List<JoinItem> joinItems(
  List<JoinConflict> conflicts,
  List<JoinSettingRow> settings,
  String language,
) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  String? time(Object? entry) {
    final at = entry is Map ? entry['generated_at'] : null;
    return at is String && at.length >= 16 ? at.substring(11, 16) : null;
  }

  String? say(JoinConflict c, Object? side) {
    if (side == null) return null;
    final map = side is Map ? side : const {};
    return switch (c.kind) {
      'about' => _text(side),
      'diary' => _text(map['text']),
      'memory' => _text((map['content'] as Map?)?['text']),
      _ => [
        _text(map['title']),
        _text(map['note']),
      ].where((s) => s.isNotEmpty).join(' · '),
    };
  }

  String day(Object? v) {
    final d = v is String ? DateTime.tryParse(v) : null;
    return d == null
        ? '$v'
        : t('${d.month} 月 ${d.day} 日', '${d.month}/${d.day}');
  }

  String status(String kind, Object? v) => switch ((kind, v)) {
    ('todos', 'open') => t('未开始', 'To do'),
    ('todos', 'doing') => t('进行中', 'In progress'),
    ('todos', 'waiting') => t('等待中', 'Waiting'),
    ('todos', 'done') => t('已完成', 'Done'),
    ('todos', 'cancelled') => t('已取消', 'Cancelled'),
    (_, 'active') => t('进行中', 'Active'),
    (_, 'paused') => t('已暂停', 'Paused'),
    (_, 'completed') => t('已完成', 'Completed'),
    (_, 'archived') => t('已归档', 'Archived'),
    _ => '$v',
  };

  /// What else tells [side] from [other] when the text may not: the fields
  /// that differ (status, due date, importance, criteria; a memory's kind,
  /// origin and expiry), else when it was last changed.
  String? detail(JoinConflict c, Object? side, Object? other) {
    if (side is! Map || other is! Map) return null;
    bool differs(String key) => !equalJson(side[key], other[key]);
    final parts = <String>[];
    if (c.kind == 'memory') {
      if (differs('kind')) parts.add(tr(language, 'kind:${side['kind']}'));
      if (differs('origin')) {
        parts.add(tr(language, 'origin:${side['origin']}'));
      }
      if (differs('valid_until')) {
        final until = side['valid_until'];
        parts.add(
          until == null
              ? t('一直有效', 'No end date')
              : t('有效至 ${day(until)}', 'Until ${day(until)}'),
        );
      }
      return parts.isEmpty ? null : parts.join(' · ');
    }
    if (!_rows.contains(c.kind)) return null;
    if (differs('status')) parts.add(status(c.kind, side['status']));
    if (differs('due')) {
      final due = side['due'];
      parts.add(
        due == null
            ? t('无截止日期', 'No due date')
            : t('${day(due)}截止', 'Due ${day(due)}'),
      );
    }
    if (differs('importance')) {
      parts.add(
        side['importance'] == 'high' ? t('重要', 'Important') : t('一般', 'Normal'),
      );
    }
    if (differs('success_criteria')) {
      final criteria = _text(side['success_criteria']).trim();
      parts.add(
        criteria.isEmpty
            ? t('没有完成标准', 'No success criteria')
            : t('完成标准：$criteria', 'Done when: $criteria'),
      );
    }
    if (parts.isEmpty && say(c, side) == say(c, other)) {
      // Only the bookkeeping differs: when each side last changed it.
      final at = DateTime.tryParse(_text(side['updated_at']))?.toLocal();
      if (at != null) {
        final hm =
            '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
        parts.add(
          t(
            '${at.month} 月 ${at.day} 日 $hm 改过',
            'Changed ${at.month}/${at.day} $hm',
          ),
        );
      }
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }

  String title(JoinConflict c) {
    switch (c.kind) {
      case 'diary':
        final parts = c.id.split('-');
        final month = int.parse(parts[1]), day = int.parse(parts[2]);
        return t('$month 月 $day 日', '$month/$day');
      case 'about':
        return t('简介', 'About');
      default:
        return '';
    }
  }

  return [
    for (final c in conflicts)
      JoinItem(
        key: c.key,
        kind: c.kind,
        title: title(c),
        space: say(c, c.space),
        mine: say(c, c.mine),
        spaceMeta: time(c.space),
        mineMeta: time(c.mine),
        spaceDetail: detail(c, c.space, c.mine),
        mineDetail: detail(c, c.mine, c.space),
        options: c.options,
      ),
    for (final s in settings)
      JoinItem(
        key: s.key,
        kind: 'setting',
        title: s.label,
        space: s.space,
        mine: s.phone,
        options: const [JoinSide.space, JoinSide.mine],
      ),
  ];
}

/// Asks for every item; null when the user cancelled (the caller leaves the
/// Space again). Never shown for an empty list.
Future<Map<String, JoinSide>?> chooseJoinConflicts(
  BuildContext context, {
  required String language,
  required List<JoinItem> items,
  Map<String, JoinSide> initial = const {},
  bool changed = false,
}) => showNovaSheet<Map<String, JoinSide>>(
  context,
  isDismissible: false,
  enableDrag: false,
  isScrollControlled: true,
  backgroundColor: Nova.sheet,
  shape: const RoundedRectangleBorder(
    borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
  ),
  builder: (_) => _JoinConflictsSheet(
    language: language,
    items: items,
    initial: initial,
    changed: changed,
  ),
);

class _Group {
  const _Group(this.kinds, this.zh, this.en, this.mark, this.tone);
  final List<String> kinds;
  final String zh, en;
  final IconData mark;
  final Color Function() tone;
}

final _groups = [
  _Group(['diary'], '日记', 'Diary', Icons.edit_note_rounded, () => Nova.amber),
  _Group(
    ['about'],
    '简介',
    'About',
    Icons.person_outline_rounded,
    () => Nova.voice,
  ),
  _Group(
    ['todos', 'ideas', 'goals'],
    '待办和目标',
    'To-dos and goals',
    Icons.check_rounded,
    () => Nova.ok,
  ),
  _Group(
    ['memory'],
    '记住的事',
    'Things to remember',
    Icons.bookmark_outline_rounded,
    () => Nova.accent,
  ),
  _Group(
    ['setting'],
    '设置',
    'Settings',
    Icons.tune_rounded,
    () => Nova.secondary,
  ),
];

class _JoinConflictsSheet extends StatefulWidget {
  const _JoinConflictsSheet({
    required this.language,
    required this.items,
    this.initial = const {},
    this.changed = false,
  });
  final String language;
  final List<JoinItem> items;

  /// Answers from before this phone changed: kept where the difference is
  /// still there with that option.
  final Map<String, JoinSide> initial;

  /// This phone changed since the Space was read and [items] is the new
  /// list.
  final bool changed;
  @override
  State<_JoinConflictsSheet> createState() => _JoinConflictsSheetState();
}

class _JoinConflictsSheetState extends State<_JoinConflictsSheet> {
  late final choices = <String, JoinSide>{
    for (final item in widget.items)
      if (widget.initial[item.key] case final side?
          when item.options.contains(side))
        item.key: side,
  };
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  /// Leaves without merging (the caller then leaves the Space); once some
  /// rows are answered, only after a confirmation.
  Future<void> _cancel() async {
    if (choices.isEmpty) {
      Navigator.pop(context);
      return;
    }
    final leave = await showCupertinoDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (dialog) => CupertinoAlertDialog(
        title: Text(t('放弃加入？', 'Stop joining?')),
        content: Text(
          t(
            '已选的 ${choices.length} 处不会保存，这部手机上的东西保持不变。',
            'The ${choices.length} choices you made are dropped; everything on this phone stays as it is.',
          ),
        ),
        actions: [
          CupertinoDialogAction(
            key: const ValueKey('join.conflicts.keep'),
            isDefaultAction: true,
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(t('继续选', 'Keep choosing')),
          ),
          CupertinoDialogAction(
            key: const ValueKey('join.conflicts.leave'),
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(t('放弃加入', 'Stop joining')),
          ),
        ],
      ),
    );
    if (leave == true && mounted) Navigator.pop(context);
  }

  void _pick(Iterable<JoinItem> items, JoinSide side) {
    HapticFeedback.selectionClick();
    setState(() {
      for (final item in items) {
        if (item.options.contains(side)) choices[item.key] = side;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items, total = items.length;
    final done = items.where((i) => choices.containsKey(i.key)).length;
    final left = total - done;
    final motion = NovaMotion.of(context);
    // Back (gesture or button) is the same as Cancel: it asks first once
    // something was chosen, since leaving drops the choices and the Space.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_cancel());
      },
      // As tall as the route lets the sheet be (it already keeps clear of
      // the safe area): the list takes what the header and button leave.
      // No grabber: the sheet does not drag away.
      child: LayoutBuilder(
        builder: (context, constraints) => SizedBox(
          height: constraints.maxHeight.isFinite
              ? constraints.maxHeight * 0.92
              : MediaQuery.sizeOf(context).height * 0.92,
          child: SafeArea(
            top: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    key: const ValueKey('join.conflicts.cancel'),
                    onPressed: () => unawaited(_cancel()),
                    child: Text(
                      t('取消', 'Cancel'),
                      style: const TextStyle(fontSize: 16),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
                  child: Text(
                    t('$total 处两边不一样', '$total things differ'),
                    style: TextStyle(
                      color: Nova.text,
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.2,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(end: total == 0 ? 0 : done / total),
                      duration: motion.reduced ? Duration.zero : motion.base,
                      curve: NovaMotion.enter,
                      builder: (_, value, _) => LinearProgressIndicator(
                        value: value,
                        minHeight: 4,
                        color: Nova.accent,
                        backgroundColor: Nova.inset,
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Text(
                    t('已选 $done / $total', '$done / $total chosen'),
                    style: TextStyle(color: Nova.tertiary, fontSize: 12),
                  ),
                ),
                if (widget.changed)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                    child: Text(
                      t(
                        '刚才这部手机上又有了变化，已按最新内容重新对比；之前的选择还在。',
                        'Something changed on this phone just now, so both sides were compared again; your earlier choices are kept.',
                      ),
                      key: const ValueKey('join.conflicts.changed'),
                      style: NovaText.body.copyWith(color: Nova.secondary),
                    ),
                  ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
                    children: [
                      for (final group in _groups)
                        ..._cards(
                          group,
                          items
                              .where((i) => group.kinds.contains(i.kind))
                              .toList(),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: SizedBox(
                    height: 52,
                    child: FilledButton(
                      key: const ValueKey('join.conflicts.merge'),
                      style: FilledButton.styleFrom(
                        backgroundColor: Nova.accent,
                        foregroundColor: Nova.onAccent,
                        disabledBackgroundColor: Nova.inset,
                        disabledForegroundColor: Nova.tertiary,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        textStyle: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      onPressed: left > 0
                          ? null
                          : () => Navigator.pop(context, Map.of(choices)),
                      child: Text(
                        left > 0
                            ? t('还差 $left 处', '$left left')
                            : t('合并', 'Merge'),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Iterable<Widget> _cards(_Group group, List<JoinItem> items) sync* {
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      final shared = items.every((x) => x.options.contains(JoinSide.both))
          ? JoinSide.values
          : const [JoinSide.space, JoinSide.mine];
      yield Container(
        key: ValueKey('join.item.${item.key}'),
        margin: const EdgeInsets.symmetric(vertical: 5),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Nova.sheetCell,
          borderRadius: BorderRadius.circular(16),
          boxShadow: const [
            BoxShadow(
              color: Color(0x0d141e32),
              blurRadius: 2,
              offset: Offset(0, 1),
            ),
            BoxShadow(
              color: Color(0x0f141e32),
              blurRadius: 18,
              offset: Offset(0, 6),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color: group.tone().withValues(alpha: 0.13),
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Icon(group.mark, size: 14, color: group.tone()),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    [
                      t(group.zh, group.en),
                      if (item.title.isNotEmpty && item.kind != 'about')
                        item.title,
                    ].join(' · '),
                    style: TextStyle(
                      color: Nova.secondary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (i == 0 && items.length > 1) _groupMenu(items, shared),
              ],
            ),
            const SizedBox(height: 10),
            if (item.kind == 'setting')
              Row(
                children: [
                  Expanded(child: _side(item, JoinSide.space)),
                  const SizedBox(width: 8),
                  Expanded(child: _side(item, JoinSide.mine)),
                ],
              )
            else ...[
              _side(item, JoinSide.space),
              const SizedBox(height: 8),
              _side(item, JoinSide.mine),
            ],
            if (item.options.contains(JoinSide.both)) ...[
              const SizedBox(height: 8),
              _Option(
                key: ValueKey('join.${item.key}.both'),
                selected: choices[item.key] == JoinSide.both,
                onTap: () => _pick([item], JoinSide.both),
                child: Row(
                  children: [
                    Icon(
                      Icons.call_merge_rounded,
                      size: 16,
                      color: choices[item.key] == JoinSide.both
                          ? Nova.accent
                          : Nova.tertiary,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      item.kind == 'diary' || item.kind == 'about'
                          ? t('两份都留，接在一起', 'Keep both, joined')
                          : t('两份都留，拆成两条', 'Keep both, as two'),
                      style: TextStyle(
                        fontSize: 14,
                        color: choices[item.key] == JoinSide.both
                            ? Nova.accentInk
                            : Nova.secondary,
                        fontWeight: choices[item.key] == JoinSide.both
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      );
    }
  }

  Widget _groupMenu(List<JoinItem> items, List<JoinSide> sides) {
    final labels = {
      JoinSide.space: (
        t('都用 Space 里的', 'All from the Space'),
        Icons.cloud_outlined,
      ),
      JoinSide.mine: (
        t('都用这部手机的', 'All from this phone'),
        Icons.smartphone_rounded,
      ),
      JoinSide.both: (
        t('都两份都留', 'Keep both for all'),
        Icons.call_merge_rounded,
      ),
    };
    return Builder(
      builder: (anchor) => InkWell(
        key: const ValueKey('join.group.all'),
        borderRadius: BorderRadius.circular(NovaRadius.control),
        onTap: () async {
          final side = await showNovaMenu<JoinSide>(
            anchor,
            keyPrefix: 'join.group.all',
            items: [
              for (final side in sides)
                NovaMenuItem(
                  value: side,
                  title: labels[side]!.$1,
                  icon: labels[side]!.$2,
                ),
            ],
          );
          if (side != null) _pick(items, side);
        },
        // A 44 pt target (HIG accessibility), though the label is small.
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Center(
              widthFactor: 1,
              child: Text(
                t('这一组全部…', 'All in this group…'),
                style: TextStyle(color: Nova.accent, fontSize: 13),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _side(JoinItem item, JoinSide side) {
    final mine = side == JoinSide.mine;
    final text = mine ? item.mine : item.space;
    final other = mine ? item.space : item.mine;
    final meta = mine ? item.mineMeta : item.spaceMeta;
    final detail = mine ? item.mineDetail : item.spaceDetail;
    final gone = text == null;
    final deleted = item.kind == 'diary'
        ? t('这天的日记删过了', 'This day’s diary was deleted')
        : mine
        ? t('你在这里删掉了这条', 'You deleted this here')
        : t('这条删掉了', 'This was deleted');
    return _Option(
      key: ValueKey('join.${item.key}.${side.name}'),
      selected: choices[item.key] == side,
      onTap: () => _pick([item], side),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                gone
                    ? Icons.delete_outline_rounded
                    : mine
                    ? Icons.smartphone_rounded
                    : Icons.cloud_outlined,
                size: 13,
                color: Nova.tertiary,
              ),
              const SizedBox(width: 5),
              Text(
                mine ? t('这部手机', 'This phone') : t('Space 里', 'In the Space'),
                style: TextStyle(color: Nova.tertiary, fontSize: 12),
              ),
              if (meta != null) ...[
                const Spacer(),
                Text(
                  meta,
                  style: TextStyle(color: Nova.tertiary, fontSize: 12),
                ),
              ],
            ],
          ),
          const SizedBox(height: 3),
          gone
              ? Text(
                  deleted,
                  style: TextStyle(color: Nova.tertiary, fontSize: 14.5),
                )
              : Text.rich(
                  _marked(text, other),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Nova.text,
                    fontSize: 14.5,
                    height: 1.4,
                  ),
                ),
          if (!gone && detail != null) ...[
            const SizedBox(height: 4),
            Text(
              detail,
              key: ValueKey('join.${item.key}.${side.name}.detail'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Nova.accentInk,
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// [text] with the part that differs from [other] on a light accent wash, so
/// the eye lands on it; the common head and tail stay plain.
TextSpan joinMarked(String text, String? other) => _marked(text, other);

TextSpan _marked(String text, String? other) {
  if (other == null || other == text) return TextSpan(text: text);
  // By user-perceived characters, so an emoji or a combined glyph is never
  // split between the plain and the marked part.
  final a = text.characters.toList(), b = other.characters.toList();
  var head = 0;
  while (head < a.length && head < b.length && a[head] == b[head]) {
    head++;
  }
  var tail = 0;
  while (tail < a.length - head &&
      tail < b.length - head &&
      a[a.length - 1 - tail] == b[b.length - 1 - tail]) {
    tail++;
  }
  // Only an edit is marked: two texts that share little are just different,
  // and a wash over most of one says nothing.
  final shorter = a.length < b.length ? a.length : b.length;
  if (head + tail == a.length || (head + tail) * 3 < shorter) {
    return TextSpan(text: text);
  }
  return TextSpan(
    children: [
      TextSpan(text: a.take(head).join()),
      TextSpan(
        text: a.sublist(head, a.length - tail).join(),
        style: TextStyle(backgroundColor: Nova.accent.withValues(alpha: 0.14)),
      ),
      TextSpan(text: a.sublist(a.length - tail).join()),
    ],
  );
}

/// One choice: a card that presses in, then shows the accent ring and a
/// filled radio dot.
class _Option extends StatefulWidget {
  const _Option({
    super.key,
    required this.selected,
    required this.onTap,
    required this.child,
  });
  final bool selected;
  final VoidCallback onTap;
  final Widget child;
  @override
  State<_Option> createState() => _OptionState();
}

class _OptionState extends State<_Option> {
  bool pressed = false;
  @override
  Widget build(BuildContext context) {
    final on = widget.selected;
    // Reduce Motion: no press-in scale; the ring and dot still fade in.
    final motion = NovaMotion.of(context);
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: on,
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => pressed = true),
        onTapCancel: () => setState(() => pressed = false),
        onTapUp: (_) => setState(() => pressed = false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: pressed && !motion.reduced ? 0.985 : 1,
          duration: motion.press,
          curve: NovaMotion.standard,
          child: AnimatedContainer(
            duration: motion.press,
            curve: NovaMotion.standard,
            padding: const EdgeInsets.fromLTRB(12, 10, 40, 11),
            decoration: BoxDecoration(
              color: on ? Nova.wash : Nova.sheet,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: on ? Nova.accent : Colors.transparent),
              boxShadow: on
                  ? [
                      BoxShadow(
                        color: Nova.accent.withValues(alpha: 0.12),
                        spreadRadius: 3,
                      ),
                    ]
                  : const [],
            ),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                widget.child,
                Positioned(
                  right: -28,
                  top: 0,
                  child: AnimatedContainer(
                    duration: motion.quick,
                    curve: NovaMotion.standard,
                    width: 18,
                    height: 18,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: on ? Nova.accent : Nova.sheetCell,
                      border: Border.all(
                        color: on ? Nova.accent : Nova.separator,
                        width: 1.5,
                      ),
                    ),
                    child: on
                        ? Center(
                            child: Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: Nova.sheetCell,
                                shape: BoxShape.circle,
                              ),
                            ),
                          )
                        : null,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
