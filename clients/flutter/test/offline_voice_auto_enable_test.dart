import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_client.dart' show AgentFailure;
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/local_models/local_model_catalog.dart';
import 'package:nova_mobile/local_models/local_model_manager.dart';
import 'package:nova_mobile/local_models/local_runtime.dart';
import 'package:nova_mobile/local_models/offline_voice_auto_enable.dart';
import 'package:nova_mobile/personal/life_host.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/services/preferences.dart';
import 'package:nova_mobile/space/space_storage.dart';
import 'package:nova_mobile/ui/app.dart';
import 'package:nova_mobile/voice/voice_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'local_life_test.dart' show MemoryLifePersistence;
import 'support/fake_audio.dart';
import 'support/local_model_fixture.dart';

class _Native implements LocalAgent {
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> args = const {},
  ]) async {}
}

class _NoTransport implements LocalModelTransport {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('transport');
}

/// A manager whose installed models and events the test sets.
class _Manager extends LocalModelManager {
  _Manager()
    : super(
        root: '/nonexistent-local-models',
        catalog: LocalModelCatalog.parse(
          File('assets/local_models/catalog.json').readAsStringSync(),
        ),
        transport: _NoTransport(),
        ramBytes: 8 << 30,
      );

  final present = <String>{};
  final _out = StreamController<LocalModelEvent>.broadcast();

  @override
  Stream<LocalModelEvent> get events => _out.stream;

  @override
  bool installed(String id) => present.contains(id);

  @override
  Future<LocalModelStatus> status(String id) async {
    final total = model(id).iosDownloadBytes;
    return present.contains(id)
        ? LocalModelStatus(id, LocalModelState.installed, total, total)
        : LocalModelStatus(id, LocalModelState.absent, 0, total);
  }

  /// [id]'s download finished.
  void finish(String id) {
    present.add(id);
    _out.add(LocalModelStateEvent(id, LocalModelState.installed));
  }
}

Future<String?> _record() =>
    const FlutterSecureStorage().read(key: VoiceSettings.storageKey);

Future<void> _saveOwnCloudAsr(VoiceSettings voice) => voice.saveAsr(
  provider: SpeechProvider.openaiCompatible,
  asr: const VoiceServiceConfiguration(
    endpoint: 'https://speech.example/v1',
    model: 'whisper-1',
    key: 'test-asr-key',
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SpaceStorage.active = null;
    SharedPreferences.setMockInitialValues({});
    OfflineVoiceAutoEnable.resetDeclined();
  });

  group('adoptLocalVoice', () {
    test('with no voice saved, both stages move on-device and undo puts '
        'nothing back', () async {
      final voice = VoiceSettings(localInstalled: (_) async => true);
      final adoption = await voice.adoptLocalVoice();
      expect(adoption.outcome, LocalVoiceAdoptionOutcome.adopted);
      final draft = (await voice.readDraft())!;
      expect(draft.pipeline, VoicePipeline.cascaded);
      expect(draft.asrProvider, SpeechProvider.local);
      expect(draft.asr.model, iosDefaultAsrId);
      expect(draft.ttsProvider, SpeechProvider.local);
      expect(draft.tts.model, iosDefaultTtsId);
      // Dictation and voice messages run on it right away.
      expect(
        (await voice.readForDictation())!.asrProvider,
        SpeechProvider.local,
      );
      expect((await voice.readForSpeech())!.ttsProvider, SpeechProvider.local);

      final before = VoiceSettings.saved.value;
      expect(await voice.undoLocalVoice(adoption), isTrue);
      expect(await _record(), isNull);
      expect(await voice.readDraft(), isNull);
      expect(VoiceSettings.saved.value, before + 1);
    });

    test('stock settings without a working key are replaced; undo restores '
        'them exactly', () async {
      final stock = const VoiceConfiguration().copyWith(
        fastLlm: const VoiceServiceConfiguration(
          endpoint: 'https://llm.example/v1',
          model: 'fast',
        ),
      );
      FlutterSecureStorage.setMockInitialValues({
        VoiceSettings.storageKey: jsonEncode(stock.toJson()),
      });
      final voice = VoiceSettings();
      final adoption = await voice.adoptLocalVoice();
      expect(adoption.outcome, LocalVoiceAdoptionOutcome.adopted);
      final draft = (await voice.readDraft())!;
      expect(draft.pipeline, VoicePipeline.cascaded);
      expect(draft.asrProvider, SpeechProvider.local);
      expect(draft.ttsProvider, SpeechProvider.local);
      // Everything else stays, so a forebrain set up earlier still applies.
      expect(draft.fastLlm.endpoint, 'https://llm.example/v1');

      expect(await voice.undoLocalVoice(adoption), isTrue);
      expect((await voice.readDraft())!.toJson(), stock.toJson());
    });

    test('a cloud voice of the user\'s own that works is left alone', () async {
      final voice = VoiceSettings();
      await _saveOwnCloudAsr(voice);
      final saved = await _record();
      final adoption = await voice.adoptLocalVoice();
      expect(adoption.outcome, LocalVoiceAdoptionOutcome.ownCloud);
      expect(await _record(), saved);
      expect(await voice.undoLocalVoice(adoption), isFalse);
      expect(await _record(), saved);
    });

    test('already on-device: nothing to do', () async {
      final voice = VoiceSettings();
      await voice.adoptLocalVoice();
      final saved = await _record();
      final again = await voice.adoptLocalVoice();
      expect(again.outcome, LocalVoiceAdoptionOutcome.unchanged);
      expect(await _record(), saved);
    });

    test('undo never overwrites a change made after the adoption', () async {
      final voice = VoiceSettings();
      final adoption = await voice.adoptLocalVoice();
      await _saveOwnCloudAsr(voice);
      final changed = await _record();
      expect(await voice.undoLocalVoice(adoption), isFalse);
      expect(await _record(), changed);
    });

    test('a save made while adoption runs is never lost', () async {
      final adoption = VoiceSettings().adoptLocalVoice();
      final save = _saveOwnCloudAsr(VoiceSettings());
      await Future.wait([adoption, save]);
      final draft = (await VoiceSettings().readDraft())!;
      expect(draft.asrProvider, SpeechProvider.openaiCompatible);
      expect(draft.asr.endpoint, 'https://speech.example/v1');
    });

    test('both stages set on-device one at a time still move calls to '
        'cascaded', () async {
      final local = const VoiceConfiguration().copyWith(
        asrProvider: SpeechProvider.local,
        asr: VoiceConfiguration.speechDefaults(SpeechProvider.local, asr: true),
        ttsProvider: SpeechProvider.local,
        tts: VoiceConfiguration.speechDefaults(
          SpeechProvider.local,
          asr: false,
        ),
      );
      FlutterSecureStorage.setMockInitialValues({
        VoiceSettings.storageKey: jsonEncode(local.toJson()),
      });
      final voice = VoiceSettings();
      expect((await voice.readDraft())!.pipeline, VoicePipeline.integrated);
      final adoption = await voice.adoptLocalVoice();
      expect(adoption.outcome, LocalVoiceAdoptionOutcome.adopted);
      expect((await voice.readDraft())!.pipeline, VoicePipeline.cascaded);
    });

    test('deleting the pack after adoption falls back to a configured cloud '
        'voice', () async {
      final voice = VoiceSettings();
      await voice.adoptLocalVoice();
      await voice.credentials.save(
        endpoint: const VoiceConfiguration().asr.endpoint,
        key: 'k',
      );
      await voice.forgetLocalModels({iosDefaultAsrId, iosDefaultTtsId});
      final draft = (await voice.readDraft())!;
      const stock = VoiceConfiguration();
      expect(draft.asrProvider, stock.asrProvider);
      expect(draft.ttsProvider, stock.ttsProvider);
    });

    test('deleting the pack with no cloud key never borrows the trial '
        'gateway', () async {
      var borrowed = 0;
      final voice = VoiceSettings(
        localInstalled: (_) async => false,
        experience: (_) async {
          borrowed++;
          return const VoiceConfiguration();
        },
      );
      await voice.saveAsr(
        provider: SpeechProvider.local,
        asr: VoiceConfiguration.speechDefaults(SpeechProvider.local, asr: true),
      );
      await voice.saveTts(
        provider: SpeechProvider.local,
        tts: VoiceConfiguration.speechDefaults(
          SpeechProvider.local,
          asr: false,
        ),
      );
      await voice.forgetLocalModels({iosDefaultAsrId, iosDefaultTtsId});
      await expectLater(voice.readForDictation(), throwsA(isA<AgentFailure>()));
      await expectLater(voice.readForSpeech(), throwsA(isA<AgentFailure>()));
      expect(borrowed, 0);
    });

    test('with the on-device model installed, calls think on the phone too '
        'and undo puts the cloud forebrain back', () async {
      final stock = const VoiceConfiguration().copyWith(
        fastLlm: const VoiceServiceConfiguration(
          endpoint: 'https://llm.example/v1',
          model: 'fast',
        ),
      );
      FlutterSecureStorage.setMockInitialValues({
        VoiceSettings.storageKey: jsonEncode(stock.toJson()),
      });
      final voice = VoiceSettings(localInstalled: (_) async => true);
      final adoption = await voice.adoptLocalVoice();
      expect(adoption.outcome, LocalVoiceAdoptionOutcome.adopted);
      final draft = (await voice.readDraft())!;
      expect(draft.fastLlmProtocol, FastLlmProtocol.local);
      expect(draft.fastLlm.model, iosLocalLlmId);
      expect(draft.fastLlm.endpoint, isEmpty);
      // The whole call is usable without any key.
      final config = (await voice.read())!;
      expect(config.fastLlmConfiguration.isLocal, isTrue);

      expect(await voice.undoLocalVoice(adoption), isTrue);
      expect((await voice.readDraft())!.toJson(), stock.toJson());
    });

    test(
      'a working cloud forebrain is kept while speech moves on-device',
      () async {
        final voice = VoiceSettings(localInstalled: (_) async => true);
        await voice.save(
          const VoiceConfiguration(
            pipeline: VoicePipeline.cascaded,
            asrProvider: SpeechProvider.local,
            asr: VoiceServiceConfiguration(model: iosDefaultAsrId),
            ttsProvider: SpeechProvider.local,
            tts: VoiceServiceConfiguration(model: iosDefaultTtsId),
            fastLlm: VoiceServiceConfiguration(
              endpoint: 'https://llm.example/v1',
              model: 'fast',
              key: 'test-llm-key',
            ),
          ),
        );
        final adoption = await voice.adoptLocalVoice();
        expect(adoption.outcome, LocalVoiceAdoptionOutcome.unchanged);
        final draft = (await voice.readDraft())!;
        expect(draft.fastLlmProtocol, FastLlmProtocol.chatCompletions);
        expect(draft.fastLlm.endpoint, 'https://llm.example/v1');
      },
    );

    test('the model landing after the pack moves an offline call with no '
        'working forebrain to it', () async {
      var llm = false;
      final voice = VoiceSettings(
        localInstalled: (id) async => !iosLocalLlmIds.contains(id) || llm,
      );
      await voice.adoptLocalVoice();
      expect(
        (await voice.readDraft())!.fastLlmProtocol,
        FastLlmProtocol.chatCompletions,
      );
      // A speaker chosen meanwhile stays when only the forebrain moves.
      final adopted = (await voice.readDraft())!;
      await voice.saveTts(
        provider: SpeechProvider.local,
        tts: adopted.tts.copyWith(voice: '7'),
      );
      llm = true;
      final adoption = await voice.adoptLocalVoice();
      expect((await voice.readDraft())!.tts.voice, '7');
      expect(adoption.outcome, LocalVoiceAdoptionOutcome.adopted);
      expect((await voice.readDraft())!.fastLlmProtocol, FastLlmProtocol.local);
      // Once there, nothing more to do.
      expect(
        (await voice.adoptLocalVoice()).outcome,
        LocalVoiceAdoptionOutcome.unchanged,
      );
    });

    test(
      'deleting the on-device model puts the forebrain back to stock',
      () async {
        final voice = VoiceSettings(
          localInstalled: (id) async => id != iosSmallLlmId,
        );
        await voice.adoptLocalVoice();
        await voice.forgetLocalModels({iosLocalLlmId});
        final draft = (await voice.readDraft())!;
        const stock = VoiceConfiguration();
        expect(draft.fastLlmProtocol, stock.fastLlmProtocol);
        expect(draft.fastLlm.toJson(), stock.fastLlm.toJson());
        // Speech stays on the phone.
        expect(draft.asrProvider, SpeechProvider.local);
        expect(draft.ttsProvider, SpeechProvider.local);
      },
    );
  });

  group('calls follow the chat model', () {
    /// A call already thinking on the phone, with [installed] on it.
    Future<VoiceSettings> localCalls(Set<String> installed) async {
      final voice = VoiceSettings(
        localInstalled: (id) async => installed.contains(id),
      );
      await voice.save(
        const VoiceConfiguration(
          pipeline: VoicePipeline.cascaded,
          asrProvider: SpeechProvider.local,
          asr: VoiceServiceConfiguration(model: iosDefaultAsrId),
          ttsProvider: SpeechProvider.local,
          tts: VoiceServiceConfiguration(model: iosDefaultTtsId),
          fastLlmProtocol: FastLlmProtocol.local,
          fastLlm: VoiceConfiguration.localFastLlmService,
        ),
      );
      return voice;
    }

    Future<void> chatOn(String id) =>
        ModelSettings(native: _Native()).useLocal(id);

    Future<String> callModel(VoiceSettings voice) async =>
        (await voice.read())!.fastLlmConfiguration.model;

    test('the chat model answers calls, as it is now', () async {
      final voice = await localCalls(iosLocalLlmIds.toSet());
      await chatOn(iosSmallLlmId);
      expect(await callModel(voice), iosSmallLlmId);
      await chatOn(iosLocalLlmId);
      expect(await callModel(voice), iosLocalLlmId);
    });

    test('with chat in the cloud, the first installed one answers', () async {
      final voice = await localCalls({iosSmallLlmId});
      expect(await callModel(voice), iosSmallLlmId);
    });

    test('a chat model that is not installed is passed over', () async {
      final voice = await localCalls({iosLocalLlmId});
      await chatOn(iosSmallLlmId);
      expect(await callModel(voice), iosLocalLlmId);
    });

    test('a local record behind a ChatGPT account does not count', () async {
      final voice = await localCalls(iosLocalLlmIds.toSet());
      await chatOn(iosSmallLlmId);
      await const FlutterSecureStorage().write(
        key: ModelSettings().chatGpt.resolvedStorageKey,
        value: jsonEncode({
          'active': 'test-client',
          'accounts': [
            {'client_id': 'test-client'},
          ],
        }),
      );
      expect(await callModel(voice), iosLocalLlmId);
    });

    test('a phone with only a smaller model moves calls to it', () async {
      final voice = VoiceSettings(
        localInstalled: (id) async => id != iosLocalLlmId,
      );
      await voice.adoptLocalVoice();
      expect((await voice.readDraft())!.localFastLlm, isTrue);
      expect(await callModel(voice), iosSmallLlmId);
    });

    test('deleting one model keeps calls on the phone while another is '
        'there', () async {
      final voice = await localCalls({iosLocalLlmId, iosSmallLlmId});
      await voice.forgetLocalModels({iosLocalLlmId});
      expect((await voice.readDraft())!.localFastLlm, isTrue);
    });
  });

  group('OfflineVoiceAutoEnable', () {
    test(
      'a smaller chat model arriving after the pack is put to use',
      () async {
        final manager = _Manager()..present.addAll(OfflineVoiceAutoEnable.pack);
        final adopted = <LocalVoiceAdoption>[];
        final watcher = OfflineVoiceAutoEnable(
          manager: manager,
          settings: VoiceSettings(
            localInstalled: (id) async => manager.present.contains(id),
          ),
          onAdopted: adopted.add,
        );
        addTearDown(watcher.dispose);
        manager.finish(iosSmallLlmId);
        await pumpEventQueue();
        await watcher.settled;
        expect(adopted.single.adopted?.localFastLlm, isTrue);
      },
    );

    test('adopts once, when the second half of the pack lands', () async {
      final manager = _Manager();
      final adopted = <LocalVoiceAdoption>[];
      final watcher = OfflineVoiceAutoEnable(
        manager: manager,
        settings: VoiceSettings(),
        onAdopted: adopted.add,
      );
      addTearDown(watcher.dispose);
      manager.finish(iosDefaultAsrId);
      await pumpEventQueue();
      await watcher.settled;
      expect(adopted, isEmpty);
      expect(await _record(), isNull);

      manager.finish(iosDefaultTtsId);
      // A repeated event finds the voice already on-device.
      manager.finish(iosDefaultTtsId);
      await pumpEventQueue();
      await watcher.settled;
      expect(adopted, hasLength(1));
      expect(
        (await VoiceSettings().readDraft())!.ttsProvider,
        SpeechProvider.local,
      );
    });

    test('keeps a working cloud voice and offers nothing', () async {
      final voice = VoiceSettings();
      await _saveOwnCloudAsr(voice);
      final saved = await _record();
      final manager = _Manager()..present.add(iosDefaultAsrId);
      final adopted = <LocalVoiceAdoption>[];
      final watcher = OfflineVoiceAutoEnable(
        manager: manager,
        settings: voice,
        onAdopted: adopted.add,
      );
      addTearDown(watcher.dispose);
      manager.finish(iosDefaultTtsId);
      await pumpEventQueue();
      await watcher.settled;
      expect(adopted, isEmpty);
      expect(await _record(), saved);
    });
  });

  group('OfflineVoiceAutoEnable at launch', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    Future<List<LocalVoiceAdoption>> launch({
      Set<String> installed = const {iosDefaultAsrId, iosDefaultTtsId},
      VoiceSettings? voice,
    }) async {
      final adopted = <LocalVoiceAdoption>[];
      final watcher = OfflineVoiceAutoEnable(
        manager: _Manager()..present.addAll(installed),
        settings: voice ?? VoiceSettings(),
        onAdopted: adopted.add,
      );
      addTearDown(watcher.dispose);
      await watcher.adoptInstalled();
      return adopted;
    }

    test('a declined answer is kept for the run even if saving it fails or '
        'the saved one cannot be read', () async {
      await OfflineVoiceAutoEnable.markDeclined();
      SharedPreferences.setMockInitialValues({});
      expect(await OfflineVoiceAutoEnable.declined(), isTrue);
      expect(await launch(), isEmpty);
    });

    test('a watcher disposed before it acts changes nothing', () async {
      final watcher = OfflineVoiceAutoEnable(
        manager: _Manager()..present.addAll(OfflineVoiceAutoEnable.pack),
        settings: VoiceSettings(),
        onAdopted: (_) => fail('offered after dispose'),
      );
      final done = watcher.adoptInstalled();
      watcher.dispose();
      await done;
      expect(await _record(), isNull);
    });

    test('an installed pack is adopted when nothing else speaks', () async {
      expect(await launch(), hasLength(1));
      expect(
        (await VoiceSettings().readDraft())!.ttsProvider,
        SpeechProvider.local,
      );
    });

    test('one half of the pack is not enough', () async {
      expect(await launch(installed: {iosDefaultTtsId}), isEmpty);
      expect(await _record(), isNull);
    });

    test('a working cloud voice of the user\'s own is untouched', () async {
      final voice = VoiceSettings();
      await _saveOwnCloudAsr(voice);
      final saved = await _record();
      expect(await launch(voice: voice), isEmpty);
      expect(await _record(), saved);
    });

    test('already on-device: no second offer on the next launch', () async {
      expect(await launch(), hasLength(1));
      expect(await launch(), isEmpty);
    });

    test('once undone it never switches again, at launch or after a '
        'download', () async {
      await OfflineVoiceAutoEnable.markDeclined();
      expect(await OfflineVoiceAutoEnable.declined(), isTrue);
      expect(await launch(), isEmpty);
      expect(await _record(), isNull);

      final manager = _Manager();
      final adopted = <LocalVoiceAdoption>[];
      final watcher = OfflineVoiceAutoEnable(
        manager: manager,
        settings: VoiceSettings(),
        onAdopted: adopted.add,
      );
      addTearDown(watcher.dispose);
      manager
        ..finish(iosDefaultAsrId)
        ..finish(iosDefaultTtsId);
      await pumpEventQueue();
      await watcher.settled;
      expect(adopted, isEmpty);
      expect(await _record(), isNull);
    });
  });

  Future<_Manager> pumpApp(
    WidgetTester tester, {
    Set<String> installed = const {},
    Map<String, Object> prefs = const {},
  }) async {
    SharedPreferences.setMockInitialValues({'language': 'en', ...prefs});
    final manager = _Manager()..present.addAll(installed);
    LocalRuntime.debugInstance = fakeRuntime(manager);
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
    return manager;
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(pumpEventQueue);
    await tester.pumpAndSettle();
  }

  testWidgets('a finished download says it switched and undo restores', (
    tester,
  ) async {
    final manager = await pumpApp(tester);
    manager
      ..finish(iosDefaultAsrId)
      ..finish(iosDefaultTtsId);
    await settle(tester);
    expect(find.text('Now using offline voice'), findsOneWidget);
    expect(
      (await tester.runAsync(() => VoiceSettings().readDraft()))!.asrProvider,
      SpeechProvider.local,
    );

    await tester.tap(find.byKey(const ValueKey('offlineVoice.undo')));
    await settle(tester);
    expect(find.text('Voice settings restored'), findsOneWidget);
    expect(await tester.runAsync(_record), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a pack already on the phone is put to use at launch; undo '
      'restores and is remembered', (tester) async {
    await pumpApp(tester, installed: {iosDefaultAsrId, iosDefaultTtsId});
    await settle(tester);
    expect(find.text('Now using offline voice'), findsOneWidget);
    expect(
      (await tester.runAsync(() => VoiceSettings().readDraft()))!.ttsProvider,
      SpeechProvider.local,
    );

    await tester.tap(find.byKey(const ValueKey('offlineVoice.undo')));
    await settle(tester);
    expect(find.text('Voice settings restored'), findsOneWidget);
    expect(await tester.runAsync(_record), isNull);
    final prefs = await tester.runAsync(SharedPreferences.getInstance);
    expect(prefs!.getBool(OfflineVoiceAutoEnable.declinedKey), isTrue);
    await tester.pumpWidget(const SizedBox());

    // The next launch leaves it alone.
    await pumpApp(
      tester,
      installed: {iosDefaultAsrId, iosDefaultTtsId},
      prefs: {OfflineVoiceAutoEnable.declinedKey: true},
    );
    await settle(tester);
    expect(find.text('Now using offline voice'), findsNothing);
    expect(await tester.runAsync(_record), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('at launch a working cloud voice is left alone and nothing is '
      'offered', (tester) async {
    await tester.runAsync(() => _saveOwnCloudAsr(VoiceSettings()));
    final saved = await tester.runAsync(_record);
    await pumpApp(tester, installed: {iosDefaultAsrId, iosDefaultTtsId});
    await settle(tester);
    expect(find.text('Now using offline voice'), findsNothing);
    expect(await tester.runAsync(_record), saved);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('with a cloud voice kept, model services says offline voice is '
      'available', (tester) async {
    await tester.runAsync(() => _saveOwnCloudAsr(VoiceSettings()));
    final manager = await pumpApp(tester);
    manager
      ..finish(iosDefaultAsrId)
      ..finish(iosDefaultTtsId);
    await settle(tester);
    expect(find.text('Now using offline voice'), findsNothing);

    await tester.tap(find.text('Me'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('home.settings')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Model services'));
    await settle(tester);
    // Each voice row keeps the cloud voice and says the phone's own is
    // ready.
    expect(find.textContaining('on-device available'), findsNWidgets(3));
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
  });
}
