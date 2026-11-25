import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/home_tab_bar.dart';
import 'package:nova_mobile/ui/pet_avatar.dart';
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
      final avatar = PetAvatarStore();
      addTearDown(avatar.dispose);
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
                avatar: avatar,
                language: language,
                onTap: (next) => setState(() => tab = next),
              ),
            ),
          ),
        ),
      );
      double? baseline;
      for (final item in HomeTab.values) {
        final key = item == HomeTab.chat
            ? find.byKey(const ValueKey('home-pet'))
            : find.text(item.label(language));
        expect(key, findsOneWidget);
        if (item != HomeTab.chat) {
          baseline ??= tester.getBottomLeft(key).dy;
          expect(tester.getBottomLeft(key).dy, closeTo(baseline, .5));
        }
        await tester.tap(key);
        await tester.pumpAndSettle();
        expect(tab, item);
      }
      // The pet looks out over the capsule, and all of it is the key.
      final pet = tester.getRect(find.byKey(const ValueKey('home-pet')));
      final capsule = tester.getRect(
        find.byKey(const ValueKey('home-capsule')),
      );
      expect(pet.center.dx, closeTo(160, .5));
      expect(pet.top, lessThan(capsule.top - 10));
      expect(pet.bottom, lessThan(capsule.bottom));
      await tester.tapAt(Offset(pet.center.dx, pet.top + 1));
      await tester.pumpAndSettle();
      expect(tab, HomeTab.chat);
      expect(page, 0);
      // Beside its head is still the page.
      await tester.tapAt(Offset(40, capsule.top - 8));
      expect(page, 1);
      expect(
        tester.getSemantics(find.bySemanticsLabel('Nova')),
        matchesSemantics(
          label: 'Nova',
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

  testWidgets('a hardware keyboard reaches every key', (tester) async {
    final avatar = PetAvatarStore();
    addTearDown(avatar.dispose);
    final opened = <HomeTab>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Scaffold(
          bottomNavigationBar: BottomAppBarTabs(
            tab: HomeTab.chat,
            avatar: avatar,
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
    final avatar = PetAvatarStore();
    addTearDown(avatar.dispose);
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
          bottomNavigationBar: BottomAppBarTabs(
            tab: HomeTab.me,
            avatar: avatar,
            onTap: (_) {},
          ),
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
    final avatar = PetAvatarStore();
    addTearDown(avatar.dispose);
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
                avatar: avatar,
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

  testWidgets('the pet wears the accent ring when open, the voice ring on a '
      'call', (tester) async {
    final avatar = PetAvatarStore();
    addTearDown(avatar.dispose);
    Future<Color> ring(HomeTab tab, {bool calling = false}) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            bottomNavigationBar: BottomAppBarTabs(
              tab: tab,
              avatar: avatar,
              calling: calling,
              onTap: (_) {},
            ),
          ),
        ),
      );
      final box = tester.widget<Container>(
        find.byKey(const ValueKey('home-pet')),
      );
      return ((box.decoration! as BoxDecoration).border! as Border).top.color;
    }

    expect(await ring(HomeTab.tasks), Colors.transparent);
    expect(await ring(HomeTab.chat), Nova.accent);
    expect(await ring(HomeTab.tasks, calling: true), Nova.voice);
  });
}
