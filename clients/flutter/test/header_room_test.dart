// The shell's header room: a taller bar may shrink into a shorter one, but
// once that is over, the pages under the header start below the bar on
// screen, not below the tallest bar ever shown.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/services/preferences.dart';
import 'package:nova_mobile/ui/app.dart';
import 'package:nova_mobile/ui/my_overview.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'agent_core_test.dart' show MemoryPersistence;
import 'support/fake_audio.dart';
import 'support/mobile_navigation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the header room falls back after a taller bar', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      'language': 'en',
      'notifications_requested_v1': true,
    });
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final host = AgentCoreHost(store: store, settings: ModelSettings());
    addTearDown(host.dispose);
    final preferences = Preferences(
      (await tester.runAsync(SharedPreferences.getInstance))!,
    );
    await tester.pumpWidget(
      NovaApp(
        audio: FakeAudio(),
        requestMicrophone: () async => false,
        agentCore: host,
        preferences: preferences,
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await settle();
    // Where 我的 starts: its list reads the inset under the header.
    double meTop() => MediaQuery.paddingOf(
      tester.element(
        find.descendant(
          of: find.byType(MyOverview),
          matching: find.byType(ListView),
        ),
      ),
    ).top;
    await tester.tap(homeTab('Me'));
    await settle();
    final before = meTop();
    await tester.tap(homeTab('Tasks'));
    await settle();
    await tester.tap(homeTab('Me'));
    await settle();
    expect(meTop(), before);
    await tester.pumpWidget(const SizedBox());
  });
}
