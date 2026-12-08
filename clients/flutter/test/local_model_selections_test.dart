import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/local_models/local_model_catalog.dart';
import 'package:nova_mobile/local_models/local_model_manager.dart';
import 'package:nova_mobile/local_models/local_model_selections.dart';
import 'package:nova_mobile/local_models/local_runtime.dart';
import 'package:nova_mobile/space/space_storage.dart';
import 'package:nova_mobile/voice/voice_settings.dart';

import 'support/local_model_fixture.dart';

class _Native implements LocalAgent {
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> args = const {},
  ]) async {}
}

Map<String, dynamic> _accounts() => {
  'active': 'test-client',
  'accounts': [
    {
      'client_id': 'test-client',
      'email': 'a@example.com',
      'model': 'gpt-test',
      'access_token': 'test-access-token',
      'refresh_token': 'test-refresh-token',
      'expires_at': DateTime.now()
          .add(const Duration(days: 1))
          .millisecondsSinceEpoch,
      'scopes': ['chatgpt.tokens.use.direct'],
    },
  ],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late LocalModelManager manager;
  late FakeLlm llm;
  late FakeSpeech speech;
  late LocalRuntime runtime;
  late ModelSettings model;
  late VoiceSettings voice;
  late SettingsLocalModelSelections selections;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SpaceStorage.active = null;
    root = Directory.systemTemp.createTempSync('local-selections');
    manager = installedManager(
      root,
      installed: [iosLocalLlmId, iosDefaultAsrId, iosDefaultTtsId],
    );
    llm = FakeLlm();
    speech = FakeSpeech();
    runtime = fakeRuntime(manager, llm: llm, speech: speech);
    model = ModelSettings(native: _Native());
    voice = VoiceSettings(localInstalled: (id) => runtime.installed(id));
    selections = SettingsLocalModelSelections(
      model: model,
      voice: voice,
      runtime: runtime,
    );
  });
  tearDown(() {
    runtime.dispose();
    root.deleteSync(recursive: true);
  });

  /// Deletes the way the row does: undo the choices, then remove the files.
  Future<void> delete(List<String> ids) async {
    await selections.release(ids);
    await manager.removePack(ids);
  }

  test('deleting the conversation model clears it and unloads it', () async {
    await model.useLocal(iosLocalLlmId);
    await runtime.ensureLlm(iosLocalLlmId);
    expect(runtime.loadedLlmDirectory, isNotNull);
    expect((await selections.usage([iosLocalLlmId])).uses, {
      LocalModelUse.conversation,
    });

    await delete([iosLocalLlmId]);

    expect(llm.unloads, 1);
    expect(runtime.loadedLlmDirectory, isNull);
    expect(manager.installed(iosLocalLlmId), isFalse);
    // Nothing routes to the deleted files: no own model is selected.
    expect(await model.readConversationDraft(), isNull);
    expect(await model.read(), isNull);
    expect(await model.hasConversationSelection(), isFalse);
  });

  test('a cloud selection is left alone by deleting the local model', () async {
    await model.save(
      endpoint: 'https://api.deepseek.com',
      model: 'deepseek-chat',
      key: 'saved-secret',
    );
    expect((await selections.usage([iosLocalLlmId])).uses, isEmpty);
    await delete([iosLocalLlmId]);
    final config = await model.read();
    expect(config?.protocol, ModelProtocol.chatCompletions);
    expect(config?.model, 'deepseek-chat');
  });

  test(
    'behind an active ChatGPT account the dormant local record is dropped, the account kept',
    () async {
      await model.useLocal(iosLocalLlmId);
      await model.storage.write(
        key: model.chatGpt.resolvedStorageKey,
        value: jsonEncode(_accounts()),
      );
      // The account is what conversations use, so the confirmation says nothing about them.
      expect((await selections.usage([iosLocalLlmId])).uses, isEmpty);

      await delete([iosLocalLlmId]);

      expect((await model.chatGpt.active())?['client_id'], 'test-client');
      expect(await model.readConversationDraft(), isNull);
      // Leaving the account later cannot revive the deleted model.
      await model.chatGpt.useApiKey();
      expect(await model.read(), isNull);
    },
  );

  test('deleting the voice pack used for dictation resets dictation', () async {
    await voice.saveAsr(
      provider: SpeechProvider.local,
      asr: VoiceConfiguration.speechDefaults(SpeechProvider.local, asr: true),
    );
    runtime.speechUsed();
    final usage = await selections.usage([iosDefaultAsrId, iosDefaultTtsId]);
    expect(usage.uses, {LocalModelUse.dictation});
    expect(usage.cloudVoiceReady, isFalse);

    await delete([iosDefaultAsrId, iosDefaultTtsId]);

    expect(speech.unloads, 1);
    // No cloud key: the offline choice stays, so nothing borrows the trial
    // gateway and dictation asks for voice settings.
    final draft = (await voice.readDraft())!;
    expect(draft.asrProvider, SpeechProvider.local);
    await expectLater(
      voice.readForDictation(),
      throwsA(
        isA<AgentFailure>().having(
          (f) => f.code,
          'code',
          'dictation_settings_required',
        ),
      ),
    );
  });

  test(
    'deleting the voice pack used for read-aloud resets read-aloud',
    () async {
      await voice.saveTts(
        provider: SpeechProvider.local,
        tts: VoiceConfiguration.speechDefaults(
          SpeechProvider.local,
          asr: false,
        ),
      );
      expect(
        (await selections.usage([iosDefaultAsrId, iosDefaultTtsId])).uses,
        {LocalModelUse.readAloud},
      );

      await voice.credentials.save(
        endpoint: const VoiceConfiguration().asr.endpoint,
        key: 'gemini-secret',
      );
      await delete([iosDefaultAsrId, iosDefaultTtsId]);

      // With a cloud key the stock voice takes over.
      final draft = (await voice.readDraft())!;
      expect(draft.ttsProvider, const VoiceConfiguration().ttsProvider);
      expect(draft.tts.model, const VoiceConfiguration().tts.model);
      expect(manager.installed(iosDefaultTtsId), isFalse);
    },
  );

  test('with a Gemini key saved the cloud voice is ready right away', () async {
    await voice.credentials.save(
      endpoint: const VoiceConfiguration().asr.endpoint,
      key: 'gemini-secret',
    );
    await voice.saveAsr(
      provider: SpeechProvider.local,
      asr: VoiceConfiguration.speechDefaults(SpeechProvider.local, asr: true),
    );
    final usage = await selections.usage([iosDefaultAsrId, iosDefaultTtsId]);
    expect(usage.cloudVoiceReady, isTrue);
    await delete([iosDefaultAsrId, iosDefaultTtsId]);
    final config = (await voice.readForDictation())!;
    expect(config.asrProvider, SpeechProvider.gemini);
    expect(config.asr.key, 'gemini-secret');
  });

  Future<void> callsOnPhone() => voice.save(
    const VoiceConfiguration().copyWith(
      pipeline: VoicePipeline.cascaded,
      asrProvider: SpeechProvider.local,
      asr: VoiceConfiguration.speechDefaults(SpeechProvider.local, asr: true),
      ttsProvider: SpeechProvider.local,
      tts: VoiceConfiguration.speechDefaults(SpeechProvider.local, asr: false),
      fastLlmProtocol: FastLlmProtocol.local,
      fastLlm: VoiceConfiguration.localFastLlmService,
    ),
  );

  test('deleting the only chat model on the phone takes offline calls with '
      'it', () async {
    await callsOnPhone();
    expect((await selections.usage([iosLocalLlmId])).uses, {
      LocalModelUse.calls,
    });
    await delete([iosLocalLlmId]);
    expect((await voice.readDraft())!.localFastLlm, isFalse);
  });

  test('with another chat model on the phone, calls move to it and nothing '
      'is said to change', () async {
    runtime.dispose();
    manager = installedManager(root, installed: [iosSmallLlmId]);
    runtime = fakeRuntime(manager, llm: llm, speech: speech);
    await callsOnPhone();
    expect((await selections.usage([iosLocalLlmId])).uses, isEmpty);
    await delete([iosLocalLlmId]);
    final config = (await voice.read())!;
    expect(config.localFastLlm, isTrue);
    expect(config.fastLlm.model, iosSmallLlmId);
  });

  group('model files are shared by every Space', () {
    const a = SpaceRecord(id: 'a', name: 'A', mode: SpaceMode.standalone);
    const b = SpaceRecord(id: 'b', name: 'B', mode: SpaceMode.standalone);
    const voiceIds = [iosDefaultAsrId, iosDefaultTtsId];
    late SpaceCatalog catalog;

    /// The settings the app builds once [space] is open.
    Future<void> open(SpaceRecord space) async {
      await catalog.select(space.id);
      model = ModelSettings(native: _Native());
      voice = VoiceSettings();
      selections = SettingsLocalModelSelections(
        model: model,
        voice: voice,
        runtime: runtime,
      );
    }

    setUp(() async {
      catalog = SpaceCatalog();
      await catalog.open();
      await catalog.add(a);
      await catalog.add(b);
      await open(a);
    });
    tearDown(() => SpaceStorage.active = null);

    test('deleting in one Space leaves none still selecting it', () async {
      await model.useLocal(iosLocalLlmId);
      await voice.saveAsr(
        provider: SpeechProvider.local,
        asr: VoiceConfiguration.speechDefaults(SpeechProvider.local, asr: true),
      );

      await open(b);
      expect((await selections.usage([iosLocalLlmId])).uses, {
        LocalModelUse.conversation,
      });
      expect((await selections.usage(voiceIds)).uses, {
        LocalModelUse.dictation,
      });
      await delete([iosLocalLlmId]);
      await delete(voiceIds);
      expect(SpaceStorage.active?.id, b.id);

      await open(a);
      // The next send in A no longer routes to the deleted files.
      expect(await model.read(), isNull);
      // No cloud key: dictation asks for settings instead of using them.
      await expectLater(voice.readForDictation(), throwsA(isA<AgentFailure>()));
    });

    test('another Space keeps a choice that does not use the files', () async {
      await model.save(
        endpoint: 'https://api.deepseek.com',
        model: 'deepseek-chat',
        key: 'saved-secret',
      );
      await open(b);
      expect((await selections.usage([iosLocalLlmId])).uses, isEmpty);
      await delete([iosLocalLlmId]);
      await open(a);
      expect((await model.read())?.model, 'deepseek-chat');
    });

    for (final signedOut in [false, true]) {
      test('a dormant record in another Space goes, its '
          '${signedOut ? 'signed-out ' : ''}account stays', () async {
        await model.useLocal(iosLocalLlmId);
        final accounts = _accounts();
        final account = (accounts['accounts'] as List).single as Map;
        // Another Space's account is never refreshed or needed to delete.
        account['expires_at'] = 0;
        if (signedOut) account.remove('access_token');
        await model.storage.write(
          key: model.chatGpt.resolvedStorageKey,
          value: jsonEncode(accounts),
        );

        await open(b);
        await delete([iosLocalLlmId]);

        await open(a);
        expect((await model.chatGpt.active())?['client_id'], 'test-client');
        expect(await model.readConversationDraft(), isNull);
      });
    }
  });
}
