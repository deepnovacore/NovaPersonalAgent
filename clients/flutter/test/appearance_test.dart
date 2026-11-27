import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/services/preferences.dart';
import 'package:nova_mobile/ui/appearance.dart';
import 'package:nova_mobile/ui/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    NovaAppearance.theme.value = ThemeMode.system;
    NovaAppearance.pip.value = PipSize.medium;
  });

  test('defaults follow the system at the medium window size', () async {
    SharedPreferences.setMockInitialValues({});
    NovaAppearance.load(Preferences(await SharedPreferences.getInstance()));
    expect(NovaAppearance.theme.value, ThemeMode.system);
    expect(NovaAppearance.pip.value, PipSize.medium);
  });

  test('saved choices load back; unknown values fall back', () async {
    SharedPreferences.setMockInitialValues({});
    final storage = await SharedPreferences.getInstance();
    final saved = Preferences(storage);
    await saved.saveThemeMode('dark');
    await saved.savePipSize('small');
    NovaAppearance.load(saved);
    expect(NovaAppearance.theme.value, ThemeMode.dark);
    expect(NovaAppearance.pip.value, PipSize.small);

    SharedPreferences.setMockInitialValues({
      'theme_mode': 'sepia',
      'pip_size': 'huge',
    });
    NovaAppearance.load(Preferences(await SharedPreferences.getInstance()));
    expect(NovaAppearance.theme.value, ThemeMode.system);
    expect(NovaAppearance.pip.value, PipSize.medium);
  });

  test('window sizes grow from small to large', () {
    final sizes = PipSize.values;
    for (var i = 1; i < sizes.length; i++) {
      expect(sizes[i].collapsed, greaterThan(sizes[i - 1].collapsed));
      expect(sizes[i].expanded, greaterThan(sizes[i - 1].expanded));
      expect(sizes[i].heightShare, greaterThan(sizes[i - 1].heightShare));
    }
  });

  testWidgets('a forced theme overrides the platform palette', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await tester.pumpWidget(
      NovaBrightness(
        brightness: NovaAppearance.brightnessFor(ThemeMode.dark),
        child: const SizedBox(),
      ),
    );
    expect(Nova.dark, isTrue);
    await tester.pumpWidget(
      NovaBrightness(
        brightness: NovaAppearance.brightnessFor(ThemeMode.system),
        child: const SizedBox(),
      ),
    );
    expect(Nova.dark, isFalse);
  });
}
