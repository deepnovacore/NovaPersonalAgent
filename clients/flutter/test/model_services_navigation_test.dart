import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/personal/life_host.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/services/preferences.dart';
import 'package:nova_mobile/ui/app.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'local_life_test.dart' show MemoryLifePersistence;
import 'support/fake_audio.dart';

void main() {
  testWidgets(
    'model hub separates model selection from the settings credential entry',
    (tester) async {
      SharedPreferences.setMockInitialValues({'language': 'en'});
      FlutterSecureStorage.setMockInitialValues({});
      final settings = ModelSettings();
      final credential = await settings.credentials.save(
        endpoint: 'https://support.example/v1',
        key: 'hidden-key',
      );
      await settings.saveSupport(
        endpoint: credential.endpoint,
        model: 'organizer',
        credentialId: credential.id,
      );
      final store = ConversationStore(MemoryLifePersistence());
      await store.open();
      final host = AgentCoreHost(store: store, settings: settings);
      addTearDown(host.dispose);
      await tester.pumpWidget(
        NovaApp(
          audio: FakeAudio(),
          requestMicrophone: () async => false,
          agentCore: host,
          lifeHost: LifeHost(repository: LocalLife(MemoryLifePersistence())),
          preferences: Preferences(await SharedPreferences.getInstance()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Me'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('home.menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('drawer.settings')));
      await tester.pumpAndSettle();
      expect(find.text('Background model'), findsNothing);
      expect(find.text('Voice settings'), findsNothing);
      expect(find.text('Configure keys'), findsOneWidget);
      await tester.tap(find.text('Model services'));
      await tester.pumpAndSettle();
      expect(find.text('Conversation model'), findsOneWidget);
      expect(find.text('Information processing'), findsOneWidget);
      expect(find.text('Voice services'), findsOneWidget);
      expect(find.text('Provider credentials'), findsNothing);
      expect(find.text('Configure keys'), findsNothing);
      expect(find.text('Separate model · organizer'), findsOneWidget);
      await tester.tap(find.text('Information processing'));
      await tester.pumpAndSettle();
      final follow = find.byKey(const ValueKey('support.follow'));
      expect(
        tester
            .widget<CupertinoSwitch>(
              find.descendant(
                of: follow,
                matching: find.byType(CupertinoSwitch),
              ),
            )
            .value,
        false,
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('model.name')))
            .controller!
            .text,
        'organizer',
      );
      await tester.tap(follow);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('model.save')));
      await tester.pumpAndSettle();
      expect(find.text('Follow chat model'), findsOneWidget);
      for (final (entry, leave) in [
        ('Conversation model', find.byType(BackButton)),
        ('Voice services', find.text('Cancel')),
      ]) {
        await tester.tap(find.text(entry));
        await tester.pumpAndSettle();
        await tester.tap(leave.last);
        await tester.pumpAndSettle();
        expect(find.text('Model services'), findsOneWidget);
        expect(find.text('Information processing'), findsOneWidget);
      }
      expect(find.text('hidden-key'), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      // Back lands on settings, not on the page beneath it.
      expect(find.text('Settings'), findsOneWidget);
      await tester.tap(find.text('Configure keys'));
      await tester.pumpAndSettle();
      expect(find.text('Configure keys'), findsOneWidget);
      expect(find.text('Providers'), findsOneWidget);
      expect(find.text('hidden-key'), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    },
  );
}
