import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/personal/personal_store.dart';
import 'package:nova_mobile/ui/home_header.dart';
import 'package:nova_mobile/ui/ideas_sheet.dart';
import 'package:nova_mobile/ui/my_overview.dart';

/// Small controls keep how they look but take a 44 pt tap: a tap in the
/// margin around the drawn shape still counts.
void main() {
  testWidgets('the ideas pill', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(child: IdeasPill(count: 3, onPressed: () => taps++)),
        ),
      ),
    );
    final pill = find.byType(IdeasPill);
    expect(tester.getSize(pill).height, 44);
    expect(tester.getSize(find.byType(Material).last).height, 36);
    await tester.tapAt(tester.getTopLeft(pill) + const Offset(20, 2));
    expect(taps, 1);
  });

  testWidgets('with no ideas the pill is the bulb alone', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(child: IdeasPill(count: 0, onPressed: () {})),
        ),
      ),
    );
    expect(find.text('想法'), findsNothing);
    expect(find.bySemanticsLabel('想法'), findsOneWidget);
    expect(tester.getSize(find.byType(Material).last), const Size(36, 36));
  });

  testWidgets('Make it a goal', (tester) async {
    final store = PersonalStore(send: (_) => true);
    addTearDown(store.dispose);
    store.setConnected(true, instance: 'one');
    store.receive({
      'type': 'personal.state',
      'revision': 1,
      'life': {
        'todos': [],
        'goals': [],
        'ideas': [
          {
            'kind': 'idea',
            'id': 'i',
            'title': 'Learn pottery',
            'status': 'open',
            'version': 1,
          },
        ],
        'profile': {'about': '', 'version': 0},
      },
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  showIdeasSheet(context, store: store, language: 'en'),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final label = find.byTooltip('Make it a goal');
    final area = find.ancestor(
      of: label,
      matching: find.byWidgetPredicate(
        (w) => w is ConstrainedBox && w.constraints.minHeight == 44,
      ),
    );
    expect(tester.getSize(area.first).height, 44);
    final pill = find
        .descendant(of: label, matching: find.byType(Material))
        .first;
    expect(tester.getSize(pill).height, 36);
    final semantics = tester.ensureSemantics();
    await tester.pump();
    expect(find.bySemanticsLabel(RegExp('Make it a goal')), findsOneWidget);
    semantics.dispose();
    // Just above the drawn pill: still the button.
    await tester.tapAt(
      Offset(tester.getCenter(label).dx, tester.getTopLeft(pill).dy - 3),
    );
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    store.setConnected(false);
    await tester.pump(const Duration(minutes: 1));
  });

  testWidgets('the Me section actions', (tester) async {
    var devices = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MyOverview(
            language: 'zh',
            onOpen: (_) {},
            device: const MyDeviceStatus(name: 'MacBook', online: true),
            onDevices: () => devices++,
          ),
        ),
      ),
    );
    final header = find.byKey(const ValueKey('my-overview.devices'));
    final action = find.ancestor(
      of: find.text('全部'),
      matching: find.byWidgetPredicate(
        (w) => w is ConstrainedBox && w.constraints.minHeight == 44,
      ),
    );
    expect(tester.getSize(action.first).height, 44);
    // The header is as tall as before (8 + 32 + 6).
    expect(tester.getSize(header).height, 46);
    await tester.tapAt(
      Offset(
        tester.getCenter(find.text('全部')).dx,
        tester.getTopLeft(action.first).dy + 2,
      ),
    );
    expect(devices, 1);
  });
}
