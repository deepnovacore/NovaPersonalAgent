import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../sync/device_targets.dart';
import 'components.dart';
import 'device_picker_sheet.dart';
import 'local_dialog.dart';
import 'motion.dart';
import 'theme.dart';

// Board cross-device-1206 ②C/D: a new task with where it runs. Only shown
// when the Space has another device; with this one alone a new task is a new
// conversation here, as before.

/// What to do and where: [target] is 'auto' or a member's device id (this
/// device's own id runs it here).
typedef NewTaskRequest = ({
  String goal,
  List<String> acceptance,
  String target,
});

Future<NewTaskRequest?> showNewTaskSheet(
  BuildContext context, {
  required List<SpaceDevice> devices,
  String language = 'zh',
}) => showNovaSheet<NewTaskRequest>(
  context,
  isScrollControlled: true,
  useSafeArea: true,
  enableDrag: false,
  builder: (_) => _NewTaskSheet(devices: devices, language: language),
);

class _NewTaskSheet extends StatefulWidget {
  const _NewTaskSheet({required this.devices, required this.language});
  final List<SpaceDevice> devices;
  final String language;

  @override
  State<_NewTaskSheet> createState() => _NewTaskSheetState();
}

class _NewTaskSheetState extends State<_NewTaskSheet> {
  final goal = TextEditingController(), acceptance = TextEditingController();
  late final dirty = editedSince([goal, acceptance], () => target);
  String target = 'auto';
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    goal.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    goal.dispose();
    acceptance.dispose();
    super.dispose();
  }

  SpaceDevice? get _auto => autoTarget(widget.devices);

  ({String title, String subtitle, String kind}) get _chosen {
    if (target == 'auto') {
      final a = _auto;
      return (
        title: t('自动', 'Automatic'),
        subtitle: a == null
            ? t('交给常开的电脑', 'An always-on computer')
            : t('现在会交给 ${a.name}', 'Goes to ${a.name} now'),
        kind: a?.kind ?? 'desktop',
      );
    }
    final d = widget.devices.firstWhere((d) => d.device == target);
    return (
      title: d.here ? t('本机', 'This device') : d.name,
      subtitle: d.here
          ? t('在这台设备上做', 'Runs here')
          : devicePresence(d, widget.language) +
                (deviceOnline(d) ? '' : t(' · 上线后开始', ' · starts once online')),
      kind: d.kind,
    );
  }

  Future<void> _pick() async {
    final a = _auto;
    final picked = await pickDeviceSheet(
      context,
      title: t('在哪台做', 'Runs on'),
      keyPrefix: 'newtask.device',
      current: target,
      options: [
        automaticOption(widget.language, a?.name),
        for (final d in widget.devices)
          deviceOption(
            d,
            widget.language,
            title: d.here ? t('本机', 'This device') : null,
            extra: !d.here && !deviceOnline(d)
                ? t('上线后开始', 'starts once online')
                : null,
          ),
      ],
    );
    if (picked != null && mounted) setState(() => target = picked);
  }

  void _done() => Navigator.pop<NewTaskRequest>(context, (
    goal: goal.text.trim(),
    acceptance: [
      for (final line in acceptance.text.split('\n'))
        if (line.trim().isNotEmpty) line.trim(),
    ],
    target: target,
  ));

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
    child: Text(text, style: TextStyle(fontSize: 13, color: Nova.tertiary)),
  );

  Widget _field(
    TextEditingController controller, {
    required String hint,
    bool autofocus = false,
    int minLines = 1,
    Key? key,
  }) => Container(
    margin: const EdgeInsets.symmetric(horizontal: 16),
    decoration: BoxDecoration(
      color: Nova.sheetCell,
      borderRadius: BorderRadius.circular(NovaRadius.panel),
    ),
    child: TextField(
      key: key,
      controller: controller,
      autofocus: autofocus,
      minLines: minLines,
      maxLines: 6,
      maxLength: 4000,
      decoration: InputDecoration(
        hintText: hint,
        counterText: '',
        border: InputBorder.none,
        filled: false,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 14,
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final chosen = _chosen;
    return UnsavedGuard(
      dirty: dirty,
      language: widget.language,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SheetHeader(
              title: t('新任务', 'New task'),
              cancel: t('取消', 'Cancel'),
              done: t('开始', 'Start'),
              onDone: goal.text.trim().isEmpty ? null : _done,
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(bottom: 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _label(t('要做什么', 'What to do')),
                    _field(
                      goal,
                      key: const ValueKey('newtask.goal'),
                      hint: t(
                        '比如：把下载目录按类型整理好',
                        'e.g. Sort the Downloads folder',
                      ),
                      autofocus: true,
                      minLines: 3,
                    ),
                    _label(t('怎样算完成（可选）', 'Done when (optional)')),
                    _field(
                      acceptance,
                      key: const ValueKey('newtask.acceptance'),
                      hint: t('比如：留一份清单给我看', 'e.g. Leave me a list'),
                    ),
                    _label(t('在哪台做', 'Runs on')),
                    NovaSection(
                      surface: Nova.sheetCell,
                      margin: const EdgeInsets.symmetric(horizontal: 16),
                      children: [
                        NovaTile(
                          key: const ValueKey('newtask.device'),
                          surface: Nova.sheetCell,
                          leading: NovaIconTile(
                            deviceIcon(chosen.kind),
                            color: NovaHue.devices,
                          ),
                          title: chosen.title,
                          subtitle: Text(chosen.subtitle),
                          trailing: const CupertinoListTileChevron(),
                          onTap: () => _pick(),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
