import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_mobile/ui/device_menu.dart';

void main() {
  testWidgets('a menu opened low on the screen ends above the keyboard', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.reset);
    late BuildContext anchor;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          resizeToAvoidBottomInset: false,
          body: Align(
            alignment: const Alignment(0, .1),
            child: Builder(
              builder: (context) {
                anchor = context;
                return const SizedBox(width: 120, height: 30);
              },
            ),
          ),
        ),
      ),
    );
    final opened = showDeviceMenu(
      anchor,
      current: 'd0',
      items: [
        for (var i = 0; i < 20; i++)
          DeviceMenuItem(
            value: 'd$i',
            icon: LucideIcons.monitor,
            title: 'Device $i',
          ),
      ],
    );
    await tester.pumpAndSettle();
    final box = tester.getRect(find.byType(SizedBox).first);
    final panel = tester.getRect(find.byType(SingleChildScrollView).last);
    // Too little room between it and the keyboard: it opens above instead,
    // never over the anchor and never under the keyboard.
    expect(panel.bottom, lessThanOrEqualTo(box.top));
    expect(panel.top, greaterThanOrEqualTo(0));
    expect(panel.bottom, lessThanOrEqualTo(844 - 300));
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(await opened, isNull);
  });

  testWidgets('with no room below, the menu opens above its anchor', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(844, 390);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 200);
    addTearDown(tester.view.reset);
    late BuildContext anchor;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          resizeToAvoidBottomInset: false,
          body: Stack(
            children: [
              Positioned(
                top: 160,
                left: 20,
                child: Builder(
                  builder: (context) {
                    anchor = context;
                    return const SizedBox(width: 120, height: 30);
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
    unawaited(
      showDeviceMenu(
        anchor,
        current: 'd0',
        items: [
          for (var i = 0; i < 3; i++)
            DeviceMenuItem(
              value: 'd$i',
              icon: LucideIcons.monitor,
              title: 'Device $i',
            ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    final panel = tester.getRect(find.byType(SingleChildScrollView).last);
    expect(panel.height, greaterThan(40));
    expect(panel.bottom, lessThanOrEqualTo(160));
  });
}
