import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../sync/task_mode.dart';
import 'device_menu.dart';
import 'home_header.dart' show HeaderKey;
import 'theme.dart';

/// Board task-permission-1209: the Tasks tab's shield, top right. Its look is
/// the Space's task mode; a pull-down chooses another, taking effect at once
/// on every device. Critical steps ask whatever it says (the footer).
class TaskModeKey extends StatelessWidget {
  const TaskModeKey({super.key, required this.store, this.language = 'zh'});
  final TaskModeStore store;
  final String language;

  String t(String zh, String en) => language == 'zh' ? zh : en;

  static IconData icon(TaskMode mode) => switch (mode) {
    TaskMode.auto => LucideIcons.shieldCheck,
    TaskMode.confirm => LucideIcons.shieldQuestion,
    TaskMode.readOnly => LucideIcons.eye,
  };

  static Color color(TaskMode mode) => switch (mode) {
    TaskMode.auto => Nova.accent,
    TaskMode.confirm => Nova.amber,
    TaskMode.readOnly => Nova.secondary,
  };

  List<DeviceMenuItem> _items() => [
    for (final (mode, title, detail) in [
      (
        TaskMode.auto,
        t('直接做', 'Just do it'),
        t(
          '运行命令、改文件、上网都不问你',
          'Runs commands, edits files and browses without asking',
        ),
      ),
      (
        TaskMode.confirm,
        t('改动前问我', 'Ask before changes'),
        t(
          '每一步要改东西前，先等你点允许',
          'Waits for your OK before each step that changes something',
        ),
      ),
      (
        TaskMode.readOnly,
        t('只看不改', "Look, don't change"),
        t(
          '只能读和查，不能改任何东西',
          'Can only read and look things up, never change anything',
        ),
      ),
    ])
      DeviceMenuItem(
        value: mode.wire,
        icon: icon(mode),
        color: color(mode),
        title: title,
        detail: detail,
      ),
  ];

  Future<void> _open(BuildContext anchor) async {
    final picked = await showDeviceMenu(
      anchor,
      items: _items(),
      current: store.value.wire,
      keyPrefix: 'tasks.mode',
      alignEnd: true,
      width: 296,
      shrinkWrap: true,
      title: t('任务怎么做', 'How tasks run'),
      infoLabel: t('说明', 'Explain'),
      footer: t(
        '删除文件、sudo、改写 git 历史，以及发消息、写 Notion 这类对外操作，总会先问你；只看不改时一律不做。对这个空间里的所有设备生效。',
        'Deleting files, sudo, rewriting git history, and anything that reaches out, like sending messages or writing to Notion, always asks you first; in Look, don\'t change, none of it happens. Applies to every device in this Space.',
      ),
    );
    if (TaskMode.parse(picked) case final mode?) unawaited(store.set(mode));
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<TaskMode>(
    valueListenable: store,
    builder: (context, mode, _) => Builder(
      builder: (anchor) => HeaderKey(
        key: const ValueKey('tasks.mode'),
        icon: icon(mode),
        color: color(mode),
        tooltip: t('任务权限', 'Task permissions'),
        onPressed: () => unawaited(_open(anchor)),
      ),
    ),
  );
}
