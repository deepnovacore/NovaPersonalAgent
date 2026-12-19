import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/services/app_update_check.dart';
import 'package:nova_mobile/ui/app_update_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const update = AppUpdate(
  version: '1.3.0',
  apkUrl: 'https://example.invalid/nearside-1.3.0-android-arm64.apk',
  pageUrl: 'https://example.invalid/v1.3.0',
  notes: 'Steadier voice. Better reminders.',
  sizeBytes: 132443339,
);

Map<String, Object?> release(String tag) => {
  'tag_name': tag,
  'html_url': 'https://example.invalid/$tag',
  'body': 'Steadier voice.',
  'assets': [
    {
      'name': 'nearside-$tag-android-arm64.apk',
      'size': 132443339,
      'browser_download_url': 'https://example.invalid/$tag.apk',
    },
  ],
};

Future<void> openSheet(WidgetTester tester, AppUpdateChecker checker) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () =>
              showAppUpdateSheet(context, checker: checker, language: 'zh'),
          child: const Text('open'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('the strip offers download, later and skip', (tester) async {
    var later = 0, skipped = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppUpdateStrip(
            update: update,
            language: 'zh',
            onLater: () => later++,
            onSkip: () => skipped++,
          ),
        ),
      ),
    );
    expect(find.text('新版本 1.3.0'), findsOneWidget);
    expect(find.text('Steadier voice.'), findsOneWidget);
    expect(find.byKey(const ValueKey('app-update.download')), findsOneWidget);
    await tester.tap(find.text('稍后'));
    await tester.tap(find.text('跳过此版本'));
    expect((later, skipped), (1, 1));
  });

  testWidgets('the sheet shows a newer release', (tester) async {
    final checker = AppUpdateChecker(
      enabled: true,
      current: '1.2.1',
      fetch: () async => release('v1.3.0'),
    );
    await openSheet(tester, checker);
    expect(find.byKey(const ValueKey('app-update.available')), findsOneWidget);
    expect(find.text('NearSide 1.3.0'), findsOneWidget);
    expect(find.textContaining('132 MB'), findsOneWidget);
    expect(find.text('下载新版'), findsOneWidget);
  });

  testWidgets('the sheet says when this is the latest', (tester) async {
    final checker = AppUpdateChecker(
      enabled: true,
      current: '1.3.0',
      fetch: () async => release('v1.3.0'),
    );
    await openSheet(tester, checker);
    expect(find.text('已是最新版本'), findsOneWidget);
  });

  testWidgets('a failed check can be retried', (tester) async {
    var calls = 0;
    final checker = AppUpdateChecker(
      enabled: true,
      current: '1.2.1',
      fetch: () async {
        if (calls++ == 0) throw const SocketException('down');
        return release('v1.3.0');
      },
    );
    await openSheet(tester, checker);
    expect(find.text('暂时查不到新版本'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('NearSide 1.3.0'), findsOneWidget);
  });
}
