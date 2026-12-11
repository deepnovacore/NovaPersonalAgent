import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_mobile/ui/disclosure.dart';
import 'package:nova_mobile/ui/motion.dart';
import 'package:nova_mobile/ui/nova_menu.dart';

Widget _app(Widget child, {bool reduced = false}) => MaterialApp(
  // Above the navigator, so a menu's own route sees it too.
  builder: (context, app) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
    child: app!,
  ),
  home: Scaffold(body: child),
);

/// The menu panel's opacity and scale while it is on its way in.
({double opacity, double scale}) _panelAt(WidgetTester tester) {
  final panel = find.byKey(const ValueKey('m:b'));
  final fade = tester.widget<FadeTransition>(
    find.ancestor(of: panel, matching: find.byType(FadeTransition)).first,
  );
  final scales = find.ancestor(
    of: panel,
    matching: find.byType(ScaleTransition),
  );
  final scale = scales.evaluate().isEmpty
      ? 1.0
      : tester.widget<ScaleTransition>(scales.first).scale.value;
  return (opacity: fade.opacity.value, scale: scale);
}

void main() {
  group('showNovaMenu', () {
    Future<Future<String?>> open(
      WidgetTester tester, {
      bool reduced = false,
    }) async {
      late BuildContext anchor;
      await tester.pumpWidget(
        _app(
          Center(
            child: Builder(
              builder: (context) {
                anchor = context;
                return const SizedBox(width: 80, height: 30);
              },
            ),
          ),
          reduced: reduced,
        ),
      );
      final result = showNovaMenu<String>(
        anchor,
        keyPrefix: 'm',
        current: 'a',
        items: const [
          NovaMenuItem(value: 'a', title: 'Alpha', icon: LucideIcons.copy),
          NovaMenuItem(value: 'b', title: 'Beta', divider: true),
          NovaMenuItem(value: 'c', title: 'Delete', destructive: true),
        ],
      );
      await tester.pump();
      return result;
    }

    testWidgets('grows from 0.92 with a fade and returns the chosen row', (
      tester,
    ) async {
      final result = await open(tester);
      await tester.pump(NovaMotion.quick ~/ 4);
      final mid = _panelAt(tester);
      expect(mid.opacity, inExclusiveRange(0, 1));
      expect(mid.scale, inExclusiveRange(.92, 1));
      await tester.pumpAndSettle();
      expect(_panelAt(tester).scale, 1);
      // The current row is checked; the destructive one is red.
      expect(find.byIcon(LucideIcons.check), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('m:b')));
      await tester.pumpAndSettle();
      expect(await result, 'b');
    });

    testWidgets('under Reduce Motion it only fades in', (tester) async {
      final result = await open(tester, reduced: true);
      await tester.pump(NovaMotion.quick ~/ 4);
      final mid = _panelAt(tester);
      expect(mid.opacity, inExclusiveRange(0, 1));
      expect(mid.scale, 1);
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(await result, isNull);
    });

    testWidgets('opens at a point for a long press', (tester) async {
      late BuildContext anchor;
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) {
              anchor = context;
              return const SizedBox.expand();
            },
          ),
        ),
      );
      showNovaMenu<int>(
        anchor,
        at: const Offset(100, 200),
        keyPrefix: 'p',
        items: const [NovaMenuItem(value: 1, title: 'One')],
      );
      await tester.pumpAndSettle();
      final row = tester.getRect(find.byKey(const ValueKey('p:1')));
      expect(row.top, greaterThan(200));
    });
  });

  testWidgets('a menu goes when the screen turns', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late BuildContext anchor;
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) {
            anchor = context;
            return const SizedBox.expand();
          },
        ),
      ),
    );
    final result = showNovaMenu<int>(
      anchor,
      at: const Offset(100, 700),
      keyPrefix: 'r',
      items: const [NovaMenuItem(value: 1, title: 'One')],
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('r:1')), findsOneWidget);
    tester.view.physicalSize = const Size(844, 390);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('r:1')), findsNothing);
    expect(await result, isNull);
  });

  group('NovaMenuField', () {
    testWidgets('shows the chosen title and reports a new choice', (
      tester,
    ) async {
      String? value;
      await tester.pumpWidget(
        _app(
          StatefulBuilder(
            builder: (context, setState) => NovaMenuField<String?>(
              keyPrefix: 'f',
              value: value,
              decoration: const InputDecoration(labelText: 'Voice'),
              onChanged: (v) => setState(() => value = v),
              items: const [
                NovaMenuItem(value: null, title: 'Default'),
                NovaMenuItem(value: 'x', title: 'Xiao'),
              ],
            ),
          ),
        ),
      );
      expect(find.text('Default'), findsOneWidget);
      await tester.tap(find.byType(NovaMenuField<String?>));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('f:x')));
      await tester.pumpAndSettle();
      expect(value, 'x');
      expect(find.text('Xiao'), findsOneWidget);
    });
  });

  group('NovaDisclosure', () {
    Future<void> pump(WidgetTester tester, {bool reduced = false}) =>
        tester.pumpWidget(
          _app(
            NovaDisclosure(
              title: const Text('More'),
              children: const [SizedBox(height: 100, child: Text('Inside'))],
            ),
            reduced: reduced,
          ),
        );

    double sizeFactor(WidgetTester tester) => tester
        .widget<SizeTransition>(
          find.ancestor(
            of: find.text('Inside'),
            matching: find.byType(SizeTransition),
          ),
        )
        .sizeFactor
        .value;

    double opacity(WidgetTester tester) => tester
        .widget<FadeTransition>(
          find
              .ancestor(
                of: find.text('Inside'),
                matching: find.byType(FadeTransition),
              )
              .first,
        )
        .opacity
        .value;

    testWidgets('opens its height and fades in, then folds away', (
      tester,
    ) async {
      await pump(tester);
      expect(find.text('Inside'), findsNothing);
      await tester.tap(find.text('More'));
      await tester.pump();
      await tester.pump(NovaMotion.base ~/ 2);
      expect(sizeFactor(tester), inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(sizeFactor(tester), 1);
      expect(tester.getSemantics(find.byType(NovaDisclosure)), isNotNull);
      await tester.tap(find.text('More'));
      await tester.pumpAndSettle();
      expect(find.text('Inside'), findsNothing);
    });

    testWidgets('under Reduce Motion the content only fades in', (
      tester,
    ) async {
      await pump(tester, reduced: true);
      await tester.tap(find.text('More'));
      await tester.pump();
      await tester.pump(NovaMotion.base ~/ 2);
      expect(sizeFactor(tester), 1);
      expect(opacity(tester), inExclusiveRange(0, 1));
      // The chevron turns at once.
      final turn = tester.widget<AnimatedRotation>(
        find.byType(AnimatedRotation),
      );
      expect(turn.duration, Duration.zero);
      await tester.pumpAndSettle();
      expect(opacity(tester), 1);
    });
  });
}
