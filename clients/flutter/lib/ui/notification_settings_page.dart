import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../space/notice_prefs.dart';
import 'components.dart';
import 'theme.dart';

// 设置 › 通知 (board B ⑤, docs/design/unified-space-p3-board-b.svg): whether a
// notice shows its content (T3), and quiet hours. Notices are decrypted on
// this phone (12-hub-spec §2.7.1).

Future<void> openNotificationSettings(
  BuildContext context, {
  required String language,
  NoticePrefsStore? store,
}) => Navigator.of(context).push<void>(
  CupertinoPageRoute(
    builder: (_) => NotificationSettingsPage(
      store: store ?? NoticePrefsStore.shared,
      language: language,
    ),
  ),
);

/// "7:00" for 07:00, as the board writes it.
String _clockLabel(String hhmm) =>
    hhmm.startsWith('0') ? hhmm.substring(1) : hhmm;

String quietHoursLabel(QuietHours? quiet, String language) => quiet == null
    ? (language == 'zh' ? '关闭' : 'Off')
    : '${_clockLabel(quiet.start)}–${_clockLabel(quiet.end)}';

class NotificationSettingsPage extends StatelessWidget {
  const NotificationSettingsPage({
    super.key,
    required this.store,
    required this.language,
  });
  final NoticePrefsStore store;
  final String language;

  String _t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) => NovaPage(
    title: _t('通知', 'Notifications'),
    body: ListenableBuilder(
      listenable: store,
      builder: (context, _) => ListView(
        padding: const EdgeInsets.only(top: 12),
        children: [
          NovaSection(
            surface: Nova.sheetCell,
            footer: _t(
              '关掉后只显示「有新结果」。内容在这台手机上解密，服务器和推送服务都看不到。',
              'When off, notifications only say there is something new. '
                  'Content is decrypted on this phone; neither the server nor '
                  'the push service can read it.',
            ),
            children: [
              NovaSwitchRow(
                title: _t('通知里显示内容', 'Show content in notifications'),
                surface: Nova.sheetCell,
                value: store.showContent,
                onChanged: store.loaded ? store.setShowContent : null,
              ),
            ],
          ),
          NovaSection(
            surface: Nova.sheetCell,
            footer: _t(
              '时段内的通知静默送达，只进通知中心。',
              'During these hours notifications arrive silently, in '
                  'Notification Center only.',
            ),
            children: [
              NovaTile(
                title: _t('免打扰时段', 'Quiet hours'),
                surface: Nova.sheetCell,
                trailing: Text(
                  quietHoursLabel(store.quietHours, language),
                  style: TextStyle(color: Nova.secondary, fontSize: 15),
                ),
                onTap: store.loaded ? () => _editQuietHours(context) : null,
              ),
            ],
          ),
        ],
      ),
    ),
  );

  Future<void> _editQuietHours(BuildContext context) => showModalBottomSheet(
    context: context,
    useSafeArea: true,
    backgroundColor: Nova.sheet,
    builder: (_) => _QuietHoursSheet(store: store, language: language),
  );
}

class _QuietHoursSheet extends StatelessWidget {
  const _QuietHoursSheet({required this.store, required this.language});
  final NoticePrefsStore store;
  final String language;

  String _t(String zh, String en) => language == 'zh' ? zh : en;

  Future<void> _pick(BuildContext context, bool start) async {
    final quiet = store.quietHours ?? defaultQuietHours;
    final current = start ? quiet.start : quiet.end;
    var picked = current;
    final parts = current.split(':').map(int.parse).toList();
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (popup) => Container(
        height: 260,
        color: Nova.sheet,
        child: SafeArea(
          top: false,
          child: CupertinoDatePicker(
            mode: CupertinoDatePickerMode.time,
            use24hFormat: true,
            initialDateTime: DateTime(2000, 1, 1, parts[0], parts[1]),
            onDateTimeChanged: (t) => picked =
                '${t.hour.toString().padLeft(2, '0')}:'
                '${t.minute.toString().padLeft(2, '0')}',
          ),
        ),
      ),
    );
    final next = start
        ? (start: picked, end: quiet.end)
        : (start: quiet.start, end: picked);
    // The same start and end is no window at all: keep what was there.
    if (next.start != next.end) await store.setQuietHours(next);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final quiet = store.quietHours;
      return Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 8),
        child: NovaSection(
          header: _t('免打扰时段', 'Quiet hours'),
          surface: Nova.sheetCell,
          children: [
            NovaSwitchRow(
              title: _t('开启', 'On'),
              surface: Nova.sheetCell,
              value: quiet != null,
              onChanged: (on) =>
                  store.setQuietHours(on ? defaultQuietHours : null),
            ),
            if (quiet != null) ...[
              NovaTile(
                title: _t('开始', 'From'),
                surface: Nova.sheetCell,
                trailing: Text(_clockLabel(quiet.start)),
                onTap: () => _pick(context, true),
              ),
              NovaTile(
                title: _t('结束', 'Until'),
                surface: Nova.sheetCell,
                trailing: Text(_clockLabel(quiet.end)),
                onTap: () => _pick(context, false),
              ),
            ],
          ],
        ),
      );
    },
  );
}
