import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/personal/life_host.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/sync/removed_notice.dart';
import 'package:nova_mobile/ui/devices_page.dart';
import 'package:nova_mobile/ui/theme.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

void main() {
  test('the notice survives a restart and goes once cleared', () async {
    final dir = await Directory.systemTemp.createTemp('removed-notice-');
    addTearDown(() => dir.delete(recursive: true));
    expect(RemovedNotice.load(dir), isNull);
    await RemovedNotice(space: 'Home', by: 'Mac').save(dir);
    final loaded = RemovedNotice.load(dir)!;
    expect((loaded.space, loaded.by, loaded.seenHome), ('Home', 'Mac', false));
    loaded.seenHome = true;
    await loaded.save(dir);
    expect(RemovedNotice.load(dir)!.seenHome, isTrue);
    await RemovedNotice.clear(dir);
    expect(RemovedNotice.load(dir), isNull);
  });

  for (final language in ['zh', 'en']) {
    testWidgets('a removed phone sees who removed it and can join again '
        '($language)', (tester) async {
      final host = LifeHost(repository: LocalLife(MemoryLifePersistence()))
        ..removedNotice = RemovedNotice(space: 'Home');
      addTearDown(host.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: DevicesPage(host: host, language: language),
        ),
      );
      await tester.pump();
      // Opening the page clears the mark on Settings › Devices.
      expect(host.removedNotice!.seenDevices, isTrue);
      expect(
        find.text(
          language == 'zh'
              ? '另一台设备 把这台手机移出了“Home”'
              : 'Another device removed this phone from “Home”',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('devices.removed.rejoin')), findsOne);
      // The page below is the plain local Space.
      expect(find.byKey(const ValueKey('devices.join')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('devices.removed.dismiss')));
      await tester.pump();
      expect(host.removedNotice, isNull);
      expect(find.byKey(const ValueKey('devices.removed')), findsNothing);
    });
  }
}
