import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/services/preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

class FailingDisplayStore extends InMemorySharedPreferencesStore {
  FailingDisplayStore()
    : super.withData({
        'flutter.show_process_main': true,
        'flutter.show_process_task': true,
      });
  @override
  Future<bool> setValue(String valueType, String key, Object value) async =>
      false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('the main chat defaults to replies only, task chats to steps', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = Preferences(await SharedPreferences.getInstance());
    expect(prefs.showProcess(mainChat: true), isFalse);
    expect(prefs.showProcess(mainChat: false), isTrue);
  });
  test('each kind of chat restores its own saved choice', () async {
    SharedPreferences.setMockInitialValues({});
    final storage = await SharedPreferences.getInstance();
    await Preferences(storage).saveShowProcess(true, mainChat: true);
    await Preferences(storage).saveShowProcess(false, mainChat: false);
    await storage.reload();
    expect(Preferences(storage).showProcess(mainChat: true), isTrue);
    expect(Preferences(storage).showProcess(mainChat: false), isFalse);
    await Preferences(storage).saveShowProcess(false, mainChat: true);
    await storage.reload();
    expect(Preferences(storage).showProcess(mainChat: true), isFalse);
    expect(Preferences(storage).showProcess(mainChat: false), isFalse);
  });
  test('failed display save keeps the old cached choice', () async {
    SharedPreferences.setMockInitialValues({
      'show_process_main': true,
      'show_process_task': true,
    });
    final storage = await SharedPreferences.getInstance();
    final previous = SharedPreferencesStorePlatform.instance;
    SharedPreferencesStorePlatform.instance = FailingDisplayStore();
    addTearDown(() => SharedPreferencesStorePlatform.instance = previous);
    final prefs = Preferences(storage);
    await expectLater(
      prefs.saveShowProcess(false, mainChat: true),
      throwsStateError,
    );
    expect(prefs.showProcess(mainChat: true), isTrue);
  });
}
