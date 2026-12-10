import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/persona/persona.dart';
import 'package:nova_mobile/persona/user_name.dart';
import 'package:nova_mobile/space/notice_prefs.dart';
import 'package:nova_mobile/space/push_client.dart';
import 'package:nova_mobile/sync/settings_sync.dart';
import 'package:nova_mobile/ui/notification_settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 设置 › 通知 (board B ⑤): the content toggle stays on this phone, quiet
// hours are the synced `quiet_hours`; both reach the native side.

class _Native implements PushPlatform {
  final prefs = <(bool, String?, String?)>[];
  var refuse = false;
  @override
  Future<void> setNoticePrefs({
    required bool showContent,
    String? quietStart,
    String? quietEnd,
  }) async {
    if (refuse) throw PlatformException(code: 'push_prefs_unavailable');
    prefs.add((showContent, quietStart, quietEnd));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('quiet_hours: read, written, and what another device sends', () async {
    final native = _Native();
    final store = NoticePrefsStore(platform: native);
    await store.load();
    final binding = PhoneSettingsBinding(
      UserNameStore(),
      PersonaStore(),
      store,
    );
    expect(binding.read()['quiet_hours'], isNull);
    expect(binding.read().containsKey('quiet_hours'), isTrue);
    await binding.write({
      'quiet_hours': {'start': '23:00', 'end': '07:00'},
    });
    expect(store.quietHours, (start: '23:00', end: '07:00'));
    expect(binding.read()['quiet_hours'], {'start': '23:00', 'end': '07:00'});
    expect(native.prefs.last, (true, '23:00', '07:00'));
    // A side left out takes the desktop's default; a bad shape changes nothing.
    await binding.write({
      'quiet_hours': {'start': '22:30', 'end': null},
    });
    expect(store.quietHours, (start: '22:30', end: '08:00'));
    await binding.write({
      'quiet_hours': {'start': '25:00', 'end': '07:00'},
    });
    expect(store.quietHours, (start: '22:30', end: '08:00'));
    await binding.write({'quiet_hours': null});
    expect(store.quietHours, isNull);
    expect(native.prefs.last, (true, null, null));
    // Kept across launches.
    await store.setQuietHours((start: '23:00', end: '07:00'));
    final again = NoticePrefsStore(platform: native);
    await again.load();
    expect(again.quietHours, (start: '23:00', end: '07:00'));
    // The native side refuses: content stays shown, as the extension has it.
    native.refuse = true;
    await again.setShowContent(false);
    expect(again.showContent, isTrue);
  });

  testWidgets('the page: content toggle and quiet hours', (tester) async {
    final native = _Native();
    final store = NoticePrefsStore(platform: native);
    await tester.runAsync(store.load);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => unawaited(
              openNotificationSettings(context, language: 'zh', store: store),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('通知里显示内容'), findsOneWidget);
    // The explanation waits behind the section's ⓘ.
    expect(find.textContaining('服务器和推送服务都看不到'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('section.info')).first);
    await tester.pumpAndSettle();
    expect(find.textContaining('服务器和推送服务都看不到'), findsOneWidget);
    expect(find.text('免打扰时段'), findsOneWidget);
    expect(find.text('关闭'), findsOneWidget);

    await tester.tap(find.text('通知里显示内容'));
    await tester.pumpAndSettle();
    expect(store.showContent, isFalse);
    expect(native.prefs.last.$1, isFalse);

    await tester.tap(find.text('免打扰时段'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('开启'));
    await tester.pumpAndSettle();
    expect(store.quietHours, defaultQuietHours);
    expect(find.text('23:00'), findsOneWidget);
    expect(find.text('7:00'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.text('23:00–7:00'), findsOneWidget);
  });
}
