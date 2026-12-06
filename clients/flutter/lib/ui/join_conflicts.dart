import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ledger/join_merge.dart';
import 'join_settings.dart';
import 'motion.dart';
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
  });

  /// The conflict key choices are returned under.
  final String key;

  /// diary, about, todos, ideas, goals, memory or setting.
  final String kind;
  final String title;

  /// What each side says; null where that side deleted it.
  final String? space, mine;
  final String? spaceMeta, mineMeta;
  final List<JoinSide> options;
}

String _text(Object? value) => value is String ? value : '';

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
}) => showNovaSheet<Map<String, JoinSide>>(
  context,
  isDismissible: false,
  enableDrag: false,
  isScrollControlled: true,
  backgroundColor: Nova.sheet,
  shape: const RoundedRectangleBorder(
    borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
  ),
  builder: (_) => _JoinConflictsSheet(language: language, items: items),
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
  const _JoinConflictsSheet({required this.language, required this.items});
  final String language;
  final List<JoinItem> items;
  @override
  State<_JoinConflictsSheet> createState() => _JoinConflictsSheetState();
}

class _JoinConflictsSheetState extends State<_JoinConflictsSheet> {
  final choices = <String, JoinSide>{};
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  /// Leaves without merging (the caller then leaves the Space); once some
  /// rows are answered, only after a confirmation.
  Future<void> _cancel() async {
    if (choices.isEmpty) {
      Navigator.pop(context);
      return;
    }
    final leave = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(t('放弃加入？', 'Stop joining?')),
        content: Text(
          t(
            '已选的 ${choices.length} 处不会保存，这部手机上的东西保持不变。',
            'The ${choices.length} choices you made are dropped; everything on this phone stays as it is.',
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('join.conflicts.keep'),
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(t('继续选', 'Keep choosing')),
          ),
          TextButton(
            key: const ValueKey('join.conflicts.leave'),
            style: TextButton.styleFrom(foregroundColor: Nova.red),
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
    final height = MediaQuery.sizeOf(context).height;
    // Back (gesture or button) is the same as Cancel: it asks first once
    // something was chosen, since leaving drops the choices and the Space.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_cancel());
      },
      child: SizedBox(
        height: height * 0.92,
        child: SafeArea(
          top: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  margin: const EdgeInsets.only(top: 7),
                  width: 36,
                  height: 5,
                  decoration: BoxDecoration(
                    color: Nova.separator,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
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
                    duration: const Duration(milliseconds: 300),
                    curve: Curves.easeOutCubic,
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
    return PopupMenuButton<JoinSide>(
      key: const ValueKey('join.group.all'),
      tooltip: '',
      position: PopupMenuPosition.under,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      onSelected: (side) => _pick(items, side),
      itemBuilder: (_) => [
        for (final side in sides)
          PopupMenuItem(
            value: side,
            child: Row(
              children: [
                Icon(labels[side]!.$2, size: 16, color: Nova.tertiary),
                const SizedBox(width: 10),
                Text(labels[side]!.$1),
              ],
            ),
          ),
      ],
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
    );
  }

  Widget _side(JoinItem item, JoinSide side) {
    final mine = side == JoinSide.mine;
    final text = mine ? item.mine : item.space;
    final other = mine ? item.space : item.mine;
    final meta = mine ? item.mineMeta : item.spaceMeta;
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
  var head = 0;
  while (head < text.length &&
      head < other.length &&
      text.codeUnitAt(head) == other.codeUnitAt(head)) {
    head++;
  }
  var tail = 0;
  while (tail < text.length - head &&
      tail < other.length - head &&
      text.codeUnitAt(text.length - 1 - tail) ==
          other.codeUnitAt(other.length - 1 - tail)) {
    tail++;
  }
  final middle = text.substring(head, text.length - tail);
  // Only an edit is marked: two texts that share little are just different,
  // and a wash over most of one says nothing.
  final shorter = text.length < other.length ? text.length : other.length;
  if (middle.isEmpty || (head + tail) * 3 < shorter) {
    return TextSpan(text: text);
  }
  return TextSpan(
    children: [
      TextSpan(text: text.substring(0, head)),
      TextSpan(
        text: middle,
        style: TextStyle(backgroundColor: Nova.accent.withValues(alpha: 0.14)),
      ),
      TextSpan(text: text.substring(text.length - tail)),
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
          scale: pressed ? 0.985 : 1,
          duration: const Duration(milliseconds: 110),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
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
                    duration: const Duration(milliseconds: 180),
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
