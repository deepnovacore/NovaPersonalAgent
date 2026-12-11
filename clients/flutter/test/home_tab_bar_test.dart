import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/glass.dart';
import 'package:nova_mobile/ui/home_tab_bar.dart';
import 'package:nova_mobile/ui/theme.dart';

void main() {
  for (final (language, scale, brightness) in [
    ('zh', 1.0, Brightness.light),
    ('en', 2.0, Brightness.dark),
  ]) {
    testWidgets('five keys fit a 320 pt phone ($language)', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.platformBrightnessTestValue = brightness;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      var tab = HomeTab.me, page = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: StatefulBuilder(
            builder: (context, setState) => Scaffold(
              extendBody: true,
              body: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => page++,
                child: const SizedBox.expand(),
              ),
              bottomNavigationBar: BottomAppBarTabs(
                tab: tab,
                language: language,
                onTap: (next) => setState(() => tab = next),
              ),
            ),
          ),
        ),
      );
      double? baseline, width;
      for (final item in HomeTab.values) {
        final key = find.text(item.label(language));
        expect(key, findsOneWidget);
        baseline ??= tester.getBottomLeft(key).dy;
        expect(tester.getBottomLeft(key).dy, closeTo(baseline, .5));
        await tester.tap(key);
        await tester.pumpAndSettle();
        expect(tab, item);
      }
      // Five equal keys, Nova in the middle.
      final capsule = tester.getRect(
        find.byKey(const ValueKey('home-capsule')),
      );
      for (final item in HomeTab.values) {
        final key = find.ancestor(
          of: find.text(item.label(language)),
          matching: find.byType(Expanded),
        );
        width ??= tester.getSize(key.first).width;
        expect(tester.getSize(key.first).width, closeTo(width, .5));
      }
      expect(
        tester.getCenter(find.text(HomeTab.chat.label(language))).dx,
        closeTo(capsule.center.dx, .5),
      );
      // Above the capsule is still the page.
      await tester.tapAt(Offset(40, capsule.top - 8));
      expect(page, 1);
      final nova = HomeTab.chat.label(language);
      expect(nova, language == 'zh' ? '诺诺' : 'Nova');
      await tester.tap(find.text(nova));
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(find.bySemanticsLabel(nova)),
        matchesSemantics(
          label: nova,
          isButton: true,
          isSelected: true,
          hasSelectedState: true,
          hasTapAction: true,
          isFocusable: true,
          hasFocusAction: true,
        ),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Nova is its own face, within the glyph slot', (tester) async {
    for (final selected in [HomeTab.chat, HomeTab.me]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: Scaffold(
            bottomNavigationBar: BottomAppBarTabs(
              tab: selected,
              language: 'zh',
              onTap: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final badge = find.byKey(const ValueKey('home-chat-badge'));
      expect(badge, findsOneWidget);
      final capsule = tester.getRect(
        find.byKey(const ValueKey('home-capsule')),
      );
      expect(capsule.height, 62);
      // No longer lifted out of the slot: it starts with the other glyphs
      // and stays inside the capsule, where the selection droplet is.
      final face = tester.getRect(find.byKey(const ValueKey('home-chat-face')));
      expect(face.size, const Size(27, 27));
      final me = tester.getRect(find.byType(CustomPaint).last);
      expect(face.top, greaterThanOrEqualTo(me.top - .5));
      expect(face.top, greaterThan(capsule.top));
      final border =
          (tester
                      .widget<Container>(
                        find.byKey(const ValueKey('home-chat-face')),
                      )
                      .decoration!
                  as BoxDecoration)
              .border!
              .top;
      expect(border.color.a, selected == HomeTab.chat ? 1 : 0);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('a hardware keyboard reaches every key', (tester) async {
    final opened = <HomeTab>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Scaffold(
          bottomNavigationBar: BottomAppBarTabs(
            tab: HomeTab.chat,
            language: 'en',
            onTap: opened.add,
          ),
        ),
      ),
    );
    for (var i = 0; i < HomeTab.values.length; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(
        i.isEven ? LogicalKeyboardKey.enter : LogicalKeyboardKey.space,
      );
      await tester.pumpAndSettle();
    }
    expect(opened.toSet(), HomeTab.values.toSet());
  });

  testWidgets('a page scrolls beneath the bar and clear of it', (tester) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(bottom: 34);
    tester.view.viewPadding = const FakeViewPadding(bottom: 34);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          extendBody: true,
          body: Builder(
            builder: (context) => ListView(
              padding: EdgeInsets.only(
                bottom: MediaQuery.paddingOf(context).bottom,
              ),
              children: [
                for (var i = 0; i < 40; i++)
                  SizedBox(height: 60, child: Text('row $i')),
              ],
            ),
          ),
          bottomNavigationBar: BottomAppBarTabs(tab: HomeTab.me, onTap: (_) {}),
        ),
      ),
    );
    expect(tester.getSize(find.byType(ListView)).height, 852);
    final bar = tester.getRect(find.byType(BottomAppBarTabs));
    expect(bar.height, homeTabBarExtent(34));
    await tester.fling(find.byType(ListView), const Offset(0, -4000), 8000);
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.text('row 39')).bottom,
      lessThanOrEqualTo(bar.top),
    );
  });

  testWidgets('the capsule is opaque, and outlined harder for contrast', (
    tester,
  ) async {
    Future<double> outline(bool contrast) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(
              size: const Size(800, 600),
              highContrast: contrast,
            ),
            child: Scaffold(
              bottomNavigationBar: BottomAppBarTabs(
                tab: HomeTab.me,
                onTap: (_) {},
              ),
            ),
          ),
        ),
      );
      final box = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey('home-capsule')),
      );
      final decoration = box.decoration as BoxDecoration;
      expect(decoration.color!.a, 1);
      return (decoration.border! as Border).top.color.a;
    }

    expect(await outline(false), lessThan(1));
    expect(await outline(true), 1);
  });

  testWidgets('the bar sinks and fades with the keyboard, its owner not '
      'rebuilt', (tester) async {
    addTearDown(tester.view.reset);
    var builds = 0;
    final taps = <HomeTab>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            builds++;
            return Scaffold(
              extendBody: true,
              body: const TextField(),
              bottomNavigationBar: HomeTabBarSlot(
                tab: HomeTab.chat,
                onTap: taps.add,
              ),
            );
          },
        ),
      ),
    );
    final extent = homeTabBarExtent(0);
    double opacity() => tester
        .widget<Opacity>(find.byKey(const ValueKey('home-tabs.keyboard')))
        .opacity;
    double barTop() => tester.getTopLeft(find.byType(BottomAppBarTabs)).dy;
    final restTop = barTop();
    final restCenter = tester.getCenter(find.byType(BottomAppBarTabs));
    final dpr = tester.view.devicePixelRatio;
    expect(opacity(), 1);
    final before = builds;
    // The keyboard rises frame by frame: the bar goes step by step, never
    // all at once, and keeps its room so the composer only moves up.
    var last = 1.0;
    for (final inset in [extent * .25, extent * .5, extent * .75]) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset * dpr);
      await tester.pump();
      expect(opacity(), lessThan(last));
      expect(opacity(), greaterThan(0));
      expect(barTop(), greaterThan(restTop));
      last = opacity();
    }
    tester.view.viewInsets = FakeViewPadding(bottom: 320 * dpr);
    await tester.pump();
    expect(opacity(), 0);
    // Gone from view: a tap where it was reaches nothing.
    await tester.tapAt(restCenter);
    expect(taps, isEmpty);
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    expect(opacity(), 1);
    expect(barTop(), restTop);
    expect(builds, before);
  });

  testWidgets('with a home indicator the composer never dips as the '
      'keyboard comes up; Reduce Motion only fades', (tester) async {
    addTearDown(tester.view.reset);
    final dpr = tester.view.devicePixelRatio;
    tester.view.padding = FakeViewPadding(bottom: 34 * dpr);
    tester.view.viewPadding = FakeViewPadding(bottom: 34 * dpr);
    Future<void> pump({bool reduced = false}) => tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
            child: Scaffold(
              extendBody: true,
              body: Builder(
                builder: (context) => Align(
                  alignment: Alignment.bottomCenter,
                  child: Padding(
                    padding: EdgeInsets.only(
                      bottom: MediaQuery.paddingOf(context).bottom,
                    ),
                    child: const SizedBox(
                      key: ValueKey('composer'),
                      height: 40,
                    ),
                  ),
                ),
              ),
              bottomNavigationBar: HomeTabBarSlot(
                tab: HomeTab.chat,
                onTap: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await pump();
    double composer() =>
        tester.getBottomLeft(find.byKey(const ValueKey('composer'))).dy;
    var last = composer();
    // The keyboard eats the safe area as it rises (Flutter's padding shrinks
    // by the inset): the composer may only ever go up.
    for (final inset in [5.0, 15.0, 30.0, 60.0, 90.0, 200.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset * dpr);
      tester.view.padding = FakeViewPadding(
        bottom: (34 - inset).clamp(0, 34) * dpr,
      );
      await tester.pump();
      expect(composer(), lessThanOrEqualTo(last + .01));
      last = composer();
    }
    // Hidden by the keyboard, its keys leave the focus order.
    final keysFocusable = tester
        .widgetList<ExcludeFocus>(
          find.ancestor(
            of: find.byType(BottomAppBarTabs),
            matching: find.byType(ExcludeFocus),
          ),
        )
        .any((e) => e.excluding);
    expect(keysFocusable, isTrue);

    // Reduce Motion: halfway up, the bar is fading but has not moved.
    tester.view.viewInsets = FakeViewPadding.zero;
    tester.view.padding = FakeViewPadding(bottom: 34 * dpr);
    await pump(reduced: true);
    final rest = tester.getTopLeft(find.byType(BottomAppBarTabs)).dy;
    tester.view.viewInsets = FakeViewPadding(bottom: 40 * dpr);
    tester.view.padding = FakeViewPadding.zero;
    await tester.pump();
    expect(tester.getTopLeft(find.byType(BottomAppBarTabs)).dy, rest);
    expect(
      tester
          .widget<Opacity>(find.byKey(const ValueKey('home-tabs.keyboard')))
          .opacity,
      inExclusiveRange(0, 1),
    );
  });

  test('reads the major version from the iOS version string', () {
    expect(osMajorVersion('Version 26.1 (Build 23B74)'), 26);
    expect(osMajorVersion('Version 17.5.1 (Build 21F90)'), 17);
    expect(osMajorVersion(''), 0);
  });

  testWidgets('on iOS 26 the keys sit on native glass and still answer', (
    tester,
  ) async {
    debugNovaGlass = true;
    addTearDown(() => debugNovaGlass = null);
    final created = <Map<Object?, Object?>>[];
    final updates = <Object?>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      if (call.method == 'create') {
        final args = call.arguments as Map<Object?, Object?>;
        created.add(
          const StandardMessageCodec().decodeMessage(
                ByteData.sublistView(args['params']! as Uint8List),
              )
              as Map<Object?, Object?>,
        );
        messenger.setMockMethodCallHandler(
          MethodChannel('nova/glass/${args['id']}'),
          (call) async => updates.add(call.arguments),
        );
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        SystemChannels.platform_views,
        null,
      ),
    );
    var tab = HomeTab.chat;
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: StatefulBuilder(
          builder: (context, setState) => Scaffold(
            extendBody: true,
            bottomNavigationBar: BottomAppBarTabs(
              tab: tab,
              onTap: (next) => setState(() => tab = next),
            ),
          ),
        ),
      ),
    );
    expect(find.byType(NovaGlassSurface), findsOneWidget);
    expect(created.single['selected'], HomeTab.chat.index);
    expect(created.single['count'], HomeTab.values.length);

    await tester.tap(find.text(HomeTab.goals.label('zh')));
    await tester.pumpAndSettle();
    expect(tab, HomeTab.goals);
    expect((updates.last! as Map)['selected'], HomeTab.goals.index);
  });
}
