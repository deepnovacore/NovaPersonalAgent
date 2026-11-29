import 'theme.dart';
import 'package:flutter/material.dart';
import '../agent/local_agent.dart';
import '../personal/local_life.dart';
import '../protocol/request_id.dart';
import 'local_dialog.dart';

/// Collect explicit user scope and consent before asking the native task host to
/// run. This deliberately only returns a native `run` payload: dispatch and
/// subsequent execution policy remain owned by the native host.
Future<Map<String, dynamic>?> requestLocalTask(
  BuildContext context, {
  required LocalAgent agent,
  LocalLife? life,
  Map<String, dynamic>? lifeSnapshot,
  String? goal,
  String? taskId,
  String language = 'zh',
}) async {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  final replies = await Future.wait<dynamic>([
    agent.call('apps'),
    agent.call('modelSettings'),
    agent.call('capabilities'),
  ]);
  if (!context.mounted) return null;
  final apps = replies[0] as List;
  final settings = replies[1] as Map;
  final capabilities = replies[2] as Map;
  final goalController = TextEditingController(text: goal ?? '');
  final acceptanceController = TextEditingController();
  String? package;
  var consent = false;
  try {
    return await showLocalDialog<Map<String, dynamic>>(
      context: context,
      dirty: editedSince([
        goalController,
        acceptanceController,
      ], () => (package, consent)),
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          title: Text(t('在这台手机执行', 'Run on this phone')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  borderRadius: BorderRadius.circular(NovaRadius.panel),
                  dropdownColor: Nova.inset,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: t('允许操作的范围', 'What it may operate'),
                  ),
                  items: apps
                      .map(
                        (app) => DropdownMenuItem<String>(
                          value: app['package'] as String,
                          child: Text(
                            app['label'] as String,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (value) => setDialog(() => package = value),
                ),
                TextField(
                  controller: goalController,
                  maxLength: 4000,
                  decoration: InputDecoration(
                    labelText: t('希望完成什么', 'What should get done'),
                  ),
                  maxLines: 2,
                ),
                TextField(
                  controller: acceptanceController,
                  maxLength: 2000,
                  decoration: InputDecoration(
                    labelText: t('怎样确认完成', 'How to tell it’s done'),
                  ),
                  maxLines: 2,
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: consent,
                  onChanged: (value) =>
                      setDialog(() => consent = value ?? false),
                  title: Text(() {
                    final ios = capabilities['platform'] == 'ios';
                    final host =
                        Uri.tryParse(
                          settings['endpoint'] as String? ?? '',
                        )?.host ??
                        t('模型服务', 'the model service');
                    return t(
                      '允许将本次目标、${ios ? '所选范围的待办／目标或日历／提醒事项内容' : '所选 App 界面和截图'}发送给 $host，模型 ${settings['model']}。',
                      'Allow sending this goal and ${ios ? 'the selected to-dos/goals or calendar/reminders' : 'the selected app’s screens and screenshots'} to $host, model ${settings['model']}.',
                    );
                  }()),
                ),
                Text(
                  capabilities['platform'] == 'ios'
                      ? t(
                          '请保持 Nova 在前台，每一步修改由你确认。进入后台会停止执行，任务最多运行 5 分钟。系统可能请求日历或提醒事项权限。',
                          'Keep Nova open; you confirm every change. Leaving the app stops the task, which runs at most 5 minutes. iOS may ask for calendar or reminders access.',
                        )
                      : t(
                          '开始后打开所选 App，并自动执行后续操作，无需逐步确认。可随时点屏幕上的停止按钮。任务最多运行 5 分钟。',
                          'Once started it opens the selected app and carries on by itself, without asking at each step. Tap the on-screen stop button anytime. The task runs at most 5 minutes.',
                        ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(t('取消', 'Cancel')),
            ),
            FilledButton(
              onPressed: !consent || package == null
                  ? null
                  : () {
                      if (goalController.text.trim().isEmpty ||
                          acceptanceController.text.trim().isEmpty) {
                        return;
                      }
                      Navigator.pop(context, {
                        'id': taskId ?? requestId(),
                        'goal': goalController.text.trim(),
                        'acceptance': acceptanceController.text.trim(),
                        'target_package': package,
                      });
                    },
              child: Text(t('开始任务', 'Start task')),
            ),
          ],
        ),
      ),
    );
  } finally {
    goalController.dispose();
    acceptanceController.dispose();
  }
}
