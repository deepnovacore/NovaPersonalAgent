// Guards for the 12-12 navigation fixes: what a tab switch or a push must
// leave mounted, and what a notification Settings does not show must leave
// unbuilt. test/perf/nav_perf_test.dart measures the costs themselves.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/services/preferences.dart';
import 'package:nova_mobile/ui/app.dart';
import 'package:nova_mobile/ui/glass.dart';
import 'package:nova_mobile/ui/motion.dart';
import 'package:nova_mobile/ui/settings_page.dart';
import 'package:nova_mobile/ui/settings_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'agent_core_test.dart' show MemoryPersistence;
import 'support/fake_audio.dart';
import 'support/mobile_navigation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the chat list keeps its place across tab switches', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      'language': 'en',
      'notifications_requested_v1': true,
    });
    final persistence = MemoryPersistence()
      ..value = jsonEncode({
        'schema_version': 1,
        'conversations': [
          {
            'id': ConversationStore.mainId,
            'backend': 'local',
            'title': 'NearSide',
            'messages': [
              for (var i = 0; i < 80; i++)
                {
                  'role': i.isEven ? 'user' : 'assistant',
                  'content': 'Message $i, long enough to take a line.',
                  'time': DateTime.utc(
                    2026,
                    12,
                    1,
                  ).add(Duration(minutes: i)).toIso8601String(),
                },
            ],
          },
        ],
      });
    final store = ConversationStore(persistence);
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
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    ScrollableState chatList() => tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byKey(const ValueKey('chat.body'), skipOffstage: false),
            matching: find.byType(Scrollable, skipOffstage: false),
          )
          .first,
    );
    final before = chatList();
    final position = before.position.pixels;
    expect(position, greaterThan(0), reason: 'the chat opens on its end');
    for (final label in ['Days', 'Tasks', 'Me']) {
      await tester.tap(homeTab(label));
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }
    await tester.tap(find.byKey(const ValueKey('home-chat-badge')));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    // The same list, never rebuilt from the top on the way.
    expect(identical(chatList(), before), isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Settings rebuilds its rows only when they change', (
    tester,
  ) async {
    final changes = ValueNotifier(0);
    var label = 'One';
    var built = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          language: () => 'en',
          sections: () {
            built++;
            return [
              SettingsSection(
                'Group',
                [('a', label, LucideIcons.bell)],
                details: {'a': 'detail'},
              ),
            ];
          },
          onOpen: (_) async {},
          changes: changes,
        ),
      ),
    );
    final group = find.byType(SettingsGroup);
    final first = tester.widget(group);
    changes.value++;
    await tester.pump();
    // Asked again, but the same rows: the group is the one already built.
    expect(built, greaterThan(1));
    expect(identical(tester.widget(group), first), isTrue);
    label = 'Two';
    changes.value++;
    await tester.pump();
    expect(find.textContaining('Two', findRichText: true), findsOneWidget);
  });

  testWidgets('glass keeps what it holds through a push and a pop', (
    tester,
  ) async {
    debugNovaGlass = true;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() {
      debugNovaGlass = null;
      debugDefaultTargetPlatformOverride = null;
    });
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      (call) async => null,
    );
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: const Scaffold(
          body: Center(
            child: NovaGlass(
              fallback: BoxDecoration(),
              child: SizedBox(width: 120, height: 44, child: TextField()),
            ),
          ),
        ),
      ),
    );
    final field = tester.state(find.byType(EditableText));
    navigator.currentState!.push(
      novaRoute<void>((_) => const Scaffold(body: Text('Next'))),
    );
    await tester.pumpAndSettle();
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(identical(tester.state(find.byType(EditableText)), field), isTrue);
    debugDefaultTargetPlatformOverride = null;
  });
}
