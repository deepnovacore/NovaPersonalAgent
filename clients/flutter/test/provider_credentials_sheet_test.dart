import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/chatgpt_accounts.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/settings/model_settings_backend.dart';
import 'package:nova_mobile/ui/provider_credentials_sheet.dart';
import 'package:nova_mobile/ui/provider_setup_page.dart';
import 'support/fake_model_http.dart';

class _Native implements LocalAgent {
  bool taskActive = false;
  int saves = 0;
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> input = const {},
  ]) async {
    if (method == 'saveModelSettings') {
      saves++;
      if (taskActive) throw StateError('stop_task_before_changing_model');
    }
    return null;
  }
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  testWidgets(
    'another provider can be managed without switching chat or exposing saved keys',
    (tester) async {
      final native = _Native();
      await ModelSettings(native: native).save(
        endpoint: 'https://api.deepseek.com',
        model: 'deepseek-flash',
        key: 'chat-secret',
      );
      final http = installModelHttp();
      native.taskActive = true;
      final settings = ModelSettings(native: native);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showProviderCredentials(
                  context,
                  settings.credentials,
                  language: 'zh',
                  onChanged: settings.refreshApiKeyProjection,
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('chat-secret'), findsNothing);
      expect(find.byType(ProviderSetupPage), findsOneWidget);
      expect(find.text('配置密钥'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('provider.add')));
      await tester.pumpAndSettle();
      final chip = find.byKey(const ValueKey('provider.chip.openai'));
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pumpAndSettle();
      final key = find.byKey(const ValueKey('provider.key'));
      await tester.ensureVisible(key);
      await tester.enterText(key, 'voice-secret');
      await tester.pump();
      final test = find.byKey(const ValueKey('provider.test'));
      await tester.ensureVisible(test);
      await tester.tap(test);
      await tester.pump();
      await http.lists.single.complete(tester, ['gpt-4.1']);
      await http.probes.single.callTool(tester);
      expect(native.saves, 1);
      expect((await settings.readApiKey())!.model, 'deepseek-flash');
      expect((await settings.readApiKey())!.key, 'chat-secret');
      final openai = await settings.credentials.resolve(
        'wss://api.openai.com/v1/realtime',
      );
      expect(openai!.key, 'voice-secret');
      expect(find.text('voice-secret'), findsNothing);
      expect(find.textContaining('当前模型未更改'), findsOneWidget);
      final raw = await const FlutterSecureStorage().read(
        key: ModelSettings.storageKey,
      );
      expect(jsonDecode(raw!)['key'], isNull);
    },
  );
  testWidgets(
    'opening key setup preserves ChatGPT and does not refresh its token',
    (tester) async {
      const storage = FlutterSecureStorage();
      final oauth = jsonEncode({
        'active': 'oaiapp_test',
        'accounts': [
          {
            'client_id': 'oaiapp_test',
            'access_token': 'oauth-secret',
            'model': 'chat',
          },
        ],
      });
      await storage.write(key: ChatGptAccounts.storageKey, value: oauth);
      final native = _Native();
      final settings = ModelSettings(native: native);
      final http = installModelHttp();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showProviderCredentials(
                  context,
                  settings.credentials,
                  modelSettings: settings,
                  onChanged: settings.refreshApiKeyProjection,
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.byType(ProviderSetupPage), findsOneWidget);
      expect(await storage.read(key: ChatGptAccounts.storageKey), oauth);
      expect(native.saves, 0);
      expect(http.lists, isEmpty);
      expect(http.probes, isEmpty);
      expect(find.text('oauth-secret'), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'editing the custom URL keeps a typed key for the same provider',
    (tester) async {
      tester.view.physicalSize = const Size(480, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final settings = ModelSettings(native: _Native());
      await settings.credentials.save(
        endpoint: 'https://api.example.test/v1',
        key: 'saved-secret',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showProviderCredentials(
                  context,
                  settings.credentials,
                  language: 'zh',
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('语音专用密钥'));
      await tester.tap(find.text('语音专用密钥'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('添加服务'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('credential.provider.custom')),
      );
      await tester.pumpAndSettle();
      const endpoint = ValueKey('credential.endpoint');
      const secret = ValueKey('credential.secret');
      await tester.enterText(find.byKey(endpoint), 'https://api.other.test/v1');
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(secret), 'typed-secret');
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(endpoint), 'https://api.other.test/v2');
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byKey(secret)).controller!.text,
        'typed-secret',
        reason: 'The URL still belongs to the same unsaved provider.',
      );
      await tester.enterText(
        find.byKey(endpoint),
        'https://api.example.test/v1',
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byKey(secret)).controller!.text,
        isEmpty,
        reason: 'A typed key must not carry over to another saved credential.',
      );
    },
  );
  testWidgets('central editor fits a small phone with large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final settings = ModelSettings(native: _Native());
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showProviderCredentials(
                context,
                settings.credentials,
                language: 'zh',
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('语音专用密钥'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    await tester.tap(find.text('语音专用密钥'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('添加服务'));
    await tester.tap(find.text('添加服务'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.enterText(
      find.byKey(const ValueKey('credential.secret')),
      'test-secret',
    );
    await tester.pump();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(await settings.credentials.list(), hasLength(1));
  });

  testWidgets(
    'a stored key closes the sheet even when applying it fails once',
    (tester) async {
      final settings = ModelSettings(native: _Native());
      var calls = 0;
      String? id;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  id = await showProviderCredentials(
                    context,
                    settings.credentials,
                    endpoint: 'https://api.elevenlabs.io/v1',
                    language: 'zh',
                    onChanged: (_) async {
                      if (calls++ == 0) throw StateError('projection');
                    },
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('ElevenLabs'), findsOneWidget);
      expect(find.text('未配置'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('credential.secret')),
        ' sk_probe\n',
      );
      await tester.pump();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(id, isNotNull);
      expect(calls, 2, reason: 'Applying is retried once before giving up.');
      expect(find.textContaining('未能应用配置'), findsNothing);
      final saved = await settings.credentials.list();
      expect(
        saved.single.key,
        'sk_probe',
        reason: 'Pasted whitespace is trimmed.',
      );
      expect(
        saved.single.label,
        'ElevenLabs',
        reason: 'Lists show a name, not a URL.',
      );
    },
  );

  testWidgets('a key with a control character is named, not saved', (
    tester,
  ) async {
    final settings = ModelSettings(native: _Native());
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showProviderCredentials(
                context,
                settings.credentials,
                endpoint: 'https://api.elevenlabs.io/v1',
                language: 'zh',
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('credential.secret')),
      'sk_a\tsk_b',
    );
    await tester.pump();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('credential.error')), findsOneWidget);
    expect(find.textContaining('控制字符'), findsOneWidget);
    expect(await settings.credentials.list(), isEmpty);
  });

  Future<ModelSettings> openSpeechAdd(
    WidgetTester tester, {
    String language = 'en',
    Future<void> Function(ModelSettings)? seed,
    bool add = true,
  }) async {
    tester.view.physicalSize = const Size(480, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final settings = ModelSettings(native: _Native());
    await seed?.call(settings);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showProviderCredentials(
                context,
                settings.credentials,
                language: language,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    final entry = language == 'zh' ? '语音专用密钥' : 'Speech-only keys';
    await tester.ensureVisible(find.text(entry));
    // The provider logos finish loading after the scroll settles; take the
    // frame that places the row before tapping it.
    await tester.pump();
    await tester.tap(find.text(entry));
    await tester.pumpAndSettle();
    if (add) {
      await tester.tap(find.byKey(const ValueKey('speech.add')));
      await tester.pumpAndSettle();
    }
    return settings;
  }

  testWidgets('closing the sheet while a lookup runs does not throw', (
    tester,
  ) async {
    await openSpeechAdd(
      tester,
      seed: (s) async => s.credentials.save(
        endpoint: 'https://api.example.test/v1',
        key: 'saved-secret',
      ),
    );
    await tester.tap(find.byKey(const ValueKey('credential.provider.custom')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('credential.endpoint')),
      'https://api.example.test/v1',
    );
    // The lookup is still in flight when the sheet goes away.
    Navigator.of(
      tester.element(find.byKey(const ValueKey('credential.endpoint'))),
    ).pop();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('a trimmed address is used and the hint follows a cleared key', (
    tester,
  ) async {
    final settings = await openSpeechAdd(
      tester,
      seed: (s) async {
        await s.credentials.save(
          endpoint: 'https://a.example.test/v1',
          key: 'a',
        );
        await s.credentials.save(
          endpoint: 'https://b.example.test/v1',
          key: 'b',
        );
      },
    );
    await tester.tap(find.byKey(const ValueKey('credential.provider.custom')));
    await tester.pumpAndSettle();
    const endpoint = ValueKey('credential.endpoint');
    await tester.enterText(find.byKey(endpoint), ' https://a.example.test/v1 ');
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('credential.secret')),
      'typed',
    );
    await tester.pump();
    const hint = 'A new key replaces the saved one';
    expect(find.text(hint), findsOneWidget);
    // Another saved credential: the typed key is dropped, so is the hint,
    // although the state stays "configured" for both.
    await tester.enterText(find.byKey(endpoint), 'https://b.example.test/v1');
    await tester.pumpAndSettle();
    expect(find.text(hint), findsNothing);
    // Saving the padded address updates the saved credential, no duplicate.
    await tester.enterText(find.byKey(endpoint), ' https://a.example.test/v1 ');
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('credential.secret')),
      'fresh',
    );
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final list = await settings.credentials.list();
    expect(list, hasLength(2));
    expect(
      list.firstWhere((e) => e.endpoint.contains('a.example')).key,
      'fresh',
    );
  });

  testWidgets('saving uses the credential the address resolves to now', (
    tester,
  ) async {
    final settings = await openSpeechAdd(
      tester,
      seed: (s) async => s.credentials.save(
        endpoint: 'https://api.groq.com/openai/v1',
        key: 'old',
      ),
    );
    // The record the sheet cached is replaced behind its back.
    final stale = (await settings.credentials.list()).single;
    await settings.credentials.delete(stale.id);
    final fresh = await settings.credentials.save(
      endpoint: 'https://api.groq.com/openai/v1',
      key: 'other',
    );
    await tester.enterText(
      find.byKey(const ValueKey('credential.secret')),
      'new-key',
    );
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('credential.error')), findsNothing);
    final list = await settings.credentials.list();
    expect(list.single.id, fresh.id);
    expect(list.single.key, 'new-key');
  });

  testWidgets('the Get one link follows the chosen service', (tester) async {
    await openSpeechAdd(tester);
    const link = ValueKey('credential.keyLink');
    expect(find.byKey(link), findsOneWidget, reason: 'Groq has a key page.');
    await tester.tap(
      find.byKey(
        const ValueKey('credential.provider.https://api.elevenlabs.io/v1'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(link), findsNothing);
    await tester.tap(
      find.byKey(
        const ValueKey('credential.provider.https://api.groq.com/openai/v1'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(link), findsOneWidget);
  });

  testWidgets('ElevenLabs and Volcengine TTS keys are speech-only and named', (
    tester,
  ) async {
    final settings = await openSpeechAdd(
      tester,
      add: false,
      seed: (s) async {
        await s.credentials.save(
          endpoint: 'https://api.elevenlabs.io/v1',
          key: 'el',
        );
        await s.credentials.save(
          endpoint: 'wss://openspeech.bytedance.com/api/v3/tts/bidirection',
          key: 'volc',
        );
      },
    );
    expect(find.text('ElevenLabs'), findsOneWidget);
    expect(find.text('Volcengine Speech'), findsOneWidget);
    expect(find.textContaining('openspeech'), findsNothing);
    final backend = LocalModelSettingsBackend(settings, credentialsOnly: true);
    expect(await backend.savedProviders(), isEmpty);
  });
}
