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
import 'dart:convert';
import 'dart:io';
import 'package:nova_mobile/local_models/local_model_catalog.dart';
import 'package:nova_mobile/local_models/local_runtime.dart';
import 'package:nova_mobile/voice/voice_settings.dart';
import 'support/local_model_fixture.dart';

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
      await tester.tap(find.byKey(const ValueKey('home.settings')));
      await tester.pumpAndSettle();
      expect(find.text('Background model'), findsNothing);
      expect(find.text('Voice settings'), findsNothing);
      // Keys live inside 模型服务, the one place for models.
      expect(find.text('Configure keys'), findsNothing);
      await tester.tap(find.text('Model services'));
      await tester.pumpAndSettle();
      expect(find.text('Conversation model'), findsOneWidget);
      expect(find.text('Memory writing'), findsOneWidget);
      expect(find.text('Calls'), findsOneWidget);
      expect(find.text('Read aloud'), findsOneWidget);
      expect(find.text('Speech to text'), findsOneWidget);
      expect(find.text('Provider credentials'), findsNothing);
      // The row carries its provider count beside the title.
      expect(find.textContaining('Keys', findRichText: true), findsOneWidget);
      expect(find.text('Separate model · organizer'), findsOneWidget);
      await tester.tap(find.text('Memory writing'));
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
      // Back to following the chat model: the row has nothing left to set.
      expect(find.text('Memory writing'), findsNothing);
      for (final (entry, leave) in [
        ('Conversation model', find.byType(BackButton)),
        ('Calls', find.text('Cancel')),
        ('Read aloud', find.text('Cancel')),
        ('Speech to text', find.text('Cancel')),
      ]) {
        await tester.tap(find.text(entry));
        await tester.pumpAndSettle();
        await tester.tap(leave.last);
        await tester.pumpAndSettle();
        expect(find.text('Model services'), findsOneWidget);
        expect(find.text('Speech to text'), findsOneWidget);
      }
      expect(find.text('hidden-key'), findsNothing);
      await tester.tap(find.textContaining('Keys', findRichText: true));
      await tester.pumpAndSettle();
      expect(find.text('Configure keys'), findsOneWidget);
      expect(find.text('Providers'), findsOneWidget);
      expect(find.text('hidden-key'), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      // Back lands on 模型服务, then on settings.
      expect(find.text('Model services'), findsWidgets);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'the conversation model row says why it is held while a reply runs, and follows the host',
    (tester) async {
      SharedPreferences.setMockInitialValues({'language': 'en'});
      FlutterSecureStorage.setMockInitialValues({});
      final store = ConversationStore(MemoryLifePersistence());
      await store.open();
      final host = AgentCoreHost(store: store, settings: ModelSettings())
        ..busy = true;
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
      await tester.tap(find.byKey(const ValueKey('home.settings')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Model services'));
      await tester.pumpAndSettle();
      const reason = 'Replying now. Change it afterwards.';
      expect(find.text(reason), findsOneWidget);
      await tester.tap(find.text('Conversation model'));
      await tester.pumpAndSettle();
      // Held: no page opened over the list.
      expect(find.text('Model services'), findsOneWidget);
      expect(find.text('Provider'), findsNothing);
      // The reply ends; the row frees itself without leaving the page.
      host.busy = false;
      // ignore: invalid_use_of_protected_member
      host.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text(reason), findsNothing);
      await tester.tap(find.text('Conversation model'));
      await tester.pumpAndSettle();
      expect(find.text('Model services'), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'model services lists the offline voice pack and on-device chat on a supported phone',
    (tester) async {
      SharedPreferences.setMockInitialValues({'language': 'en'});
      FlutterSecureStorage.setMockInitialValues({
        VoiceSettings.storageKey: jsonEncode(
          const VoiceConfiguration()
              .copyWith(
                pipeline: VoicePipeline.cascaded,
                asrProvider: SpeechProvider.local,
                asr: VoiceConfiguration.speechDefaults(
                  SpeechProvider.local,
                  asr: true,
                ),
              )
              .toJson(),
        ),
      });
      final root = Directory.systemTemp.createTempSync('nova-local-ui');
      addTearDown(() => root.deleteSync(recursive: true));
      LocalRuntime.debugInstance = fakeRuntime(
        installedManager(root, installed: [iosDefaultAsrId, iosDefaultTtsId]),
      );
      addTearDown(() => LocalRuntime.debugInstance = null);
      final store = ConversationStore(MemoryLifePersistence());
      await store.open();
      final host = AgentCoreHost(store: store, settings: ModelSettings());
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
      await tester.tap(find.byKey(const ValueKey('home.settings')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Model services'));
      await tester.pumpAndSettle();
      // Launch adopts the installed pack for speech and dictation too: the
      // three voice rows say so.
      expect(find.text('On-device'), findsNWidgets(3));
      expect(find.text('Offline voice and on-device chat'), findsOneWidget);
      expect(find.text('Offline voice'), findsOneWidget);
      expect(find.text('Installed'), findsOneWidget);
      // The chat models sit one level down, behind a single row.
      expect(find.text('Qwen3.5 2B'), findsNothing);
      expect(find.text('2 to choose from'), findsOneWidget);
      expect(find.textContaining('On-device models only chat'), findsOneWidget);
      // Below the fold since the chat voice row: scroll to it first.
      final chatModels = find.byKey(const ValueKey('localModels.chatModels'));
      await tester.ensureVisible(chatModels);
      await tester.pumpAndSettle();
      await tester.tap(chatModels);
      await tester.pumpAndSettle();
      expect(find.text('On-device chat models'), findsOneWidget);
      for (final name in ['Qwen3.5 2B', 'Qwen3.5 0.8B']) {
        expect(find.text(name), findsOneWidget);
      }
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    },
  );
}
