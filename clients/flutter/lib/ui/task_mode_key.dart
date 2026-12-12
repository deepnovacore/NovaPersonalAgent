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
        t('自动执行', 'Run automatically'),
        t(
          '运行命令、修改文件、访问网页均不再确认',
          'Runs commands, edits files and opens web pages without confirmation',
        ),
      ),
      (
        TaskMode.confirm,
        t('修改前确认', 'Confirm before changes'),
        t('每次修改前需点按「允许」', 'Each change needs a tap on Allow first'),
      ),
      (
        TaskMode.readOnly,
        t('只读', 'Read only'),
        t(
          '仅可读取与检索，不做任何修改',
          'Can only read and look things up; makes no changes',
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
      title: t('任务执行权限', 'Task permissions'),
      infoLabel: t('说明', 'Explain'),
      footer: t(
        '删除文件、sudo、改写 git 历史，以及发消息、写 Notion 这类对外操作，始终需要确认；只读模式下一律不执行。适用于空间内所有设备。',
        'Deleting files, sudo, rewriting git history, and outbound actions such as sending messages or writing to Notion always need confirmation. In Read only, none of them run. Applies to every device in this Space.',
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
