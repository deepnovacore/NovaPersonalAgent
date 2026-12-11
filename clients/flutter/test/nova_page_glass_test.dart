import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/components.dart';
import 'package:nova_mobile/ui/glass.dart';
import 'package:nova_mobile/ui/home_header.dart';

void main() {
  tearDown(() => debugNovaGlass = null);

  Future<void> pump(WidgetTester tester) => tester.pumpWidget(
    MaterialApp(
      home: NovaPage(
        title: '设备',
        actions: [
          IconButton(
            key: const ValueKey('page.action'),
            onPressed: () {},
            icon: const Icon(Icons.add),
          ),
        ],
        body: ListView(
          children: [for (var i = 0; i < 40; i++) ListTile(title: Text('$i'))],
        ),
      ),
    ),
  );

  testWidgets('on glass a pushed page gets the glass bar and a top fade', (
    tester,
  ) async {
    debugNovaGlass = true;
    await pump(tester);
    expect(find.byType(NovaNavBar), findsOneWidget);
    expect(find.byType(AppBar), findsNothing);
    expect(
      find.descendant(
        of: find.byType(NovaNavBar),
        matching: find.byKey(const ValueKey('page.action')),
      ),
      findsOneWidget,
    );
    expect(find.text('设备'), findsOneWidget);
    // The list fades out at the bar's lower edge, and starts below it.
    expect(
      find.ancestor(of: find.text('0'), matching: find.byType(NovaTopFade)),
      findsOneWidget,
    );
    expect(
      tester.getTopLeft(find.text('0')).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(find.byType(NovaNavBar)).dy),
    );
  });

  testWidgets('a glass bar has a back key only where it can go back', (
    tester,
  ) async {
    debugNovaGlass = true;
    await pump(tester);
    // The first route: nowhere to go back to.
    expect(find.byTooltip('Back'), findsNothing);
    // The page's icon key is a glass key now.
    expect(
      find.ancestor(
        of: find.byIcon(Icons.add),
        matching: find.byType(HeaderKey),
      ),
      findsOneWidget,
    );
    final semantics = tester.ensureSemantics();
    expect(
      tester.getSemantics(find.text('设备')),
      matchesSemantics(label: '设备', isHeader: true, namesRoute: true),
    );
    semantics.dispose();
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => const NovaPage(title: '二级', body: SizedBox()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('Back'), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('二级'), findsNothing);
  });

  testWidgets('off glass it keeps its Material bar and no fade', (
    tester,
  ) async {
    debugNovaGlass = false;
    await pump(tester);
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byType(NovaNavBar), findsNothing);
    expect(find.byType(NovaTopFade), findsNothing);
  });

  testWidgets('a key built for its menu anchor and the leading key turn '
      'glass too; a rich title keeps its words', (tester) async {
    debugNovaGlass = true;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: novaPageBar(
            AppBar(
              leading: IconButton(
                key: const ValueKey('page.lead'),
                onPressed: () {},
                icon: const Icon(Icons.menu),
              ),
              title: const Text.rich(TextSpan(text: '记忆')),
              actions: [
                Builder(
                  builder: (anchor) => IconButton(
                    key: const ValueKey('page.more'),
                    onPressed: () {},
                    icon: const Icon(Icons.more_horiz),
                  ),
                ),
              ],
            ),
          ),
          body: const SizedBox(),
        ),
      ),
    );
    for (final key in ['page.lead', 'page.more']) {
      expect(tester.widget(find.byKey(ValueKey(key))), isA<HeaderKey>());
    }
    expect(find.text('记忆'), findsOneWidget);
  });

  testWidgets('a full-screen dialog closes with ✕ rather than going back', (
    tester,
  ) async {
    debugNovaGlass = true;
    await pump(tester);
    tester
        .state<NavigatorState>(find.byType(Navigator))
        .push(
          MaterialPageRoute<void>(
            fullscreenDialog: true,
            builder: (_) => const NovaPage(title: '编辑', body: SizedBox()),
          ),
        );
    await tester.pumpAndSettle();
    expect(find.byTooltip('Close'), findsOneWidget);
    expect(find.byTooltip('Back'), findsNothing);
  });
}
