import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_presets.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/ui/theme.dart';
import 'package:nova_mobile/voice/voice_settings.dart';
import 'package:nova_mobile/voice/voice_settings_sheet.dart';

const _openButton = ValueKey('open-voice-settings');
const _tabIntegrated = ValueKey('pipeline.tab.integrated');
const _tabCascaded = ValueKey('pipeline.tab.cascaded');
const _providerKey = ValueKey('integrated.provider');
const _modelKey = ValueKey('integrated.model');
const _voiceKey = ValueKey('integrated.voice');
const _keyKey = ValueKey('integrated.key');
const _asrProviderKey = ValueKey('asr.provider');
const _ttsProviderKey = ValueKey('tts.provider');
const _fastLlmProtocolKey = ValueKey('fastLlm.protocol');
const _zhIntegratedTab = '实时';
const _zhCascadedTab = '分步';

VoiceServiceConfiguration _builtIn(
  IntegratedVoiceService provider, {
  String? model,
  String? voice,
  String key = '',
  String? endpoint,
}) {
  final defaults = VoiceConfiguration.integratedDefaults(provider);
  return defaults.copyWith(
    endpoint: endpoint ?? defaults.endpoint,
    model: model ?? defaults.model,
    voice: voice ?? defaults.voice,
    key: key,
  );
}

/// Valid cascaded sub-configurations so the sheet can save in either mode.
VoiceConfiguration _validCascaded({
  VoicePipeline pipeline = VoicePipeline.cascaded,
}) {
  const defaults = VoiceConfiguration();
  return defaults.copyWith(
    pipeline: pipeline,
    // Recognition and synthesis default to one provider, which has one key.
    asr: defaults.asr.copyWith(key: 'speech-key'),
    tts: defaults.tts.copyWith(key: 'speech-key'),
    fastLlm: const VoiceServiceConfiguration(
      endpoint: 'https://example.com/v1/chat/completions',
      model: 'fast-model',
      key: 'llm-key',
    ),
  );
}

Future<void> _openSettings(
  WidgetTester tester, {
  VoiceConfiguration? initial,
  String language = 'zh',
  Size surfaceSize = const Size(1000, 1800),
  Map<String, String> storageValues = const {},
  bool speechOnly = false,
}) async {
  tester.view.physicalSize = surfaceSize;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  FlutterSecureStorage.setMockInitialValues({
    ...storageValues,
    if (initial != null) VoiceSettings.storageKey: jsonEncode(initial.toJson()),
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: novaTheme(),
      darkTheme: novaTheme(Brightness.dark),
      builder: (_, child) => NovaBrightness(child: child!),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(
              key: _openButton,
              onPressed: () => showVoiceSettings(
                context,
                VoiceSettings(),
                language: language,
                speechOnly: speechOnly,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(_openButton));
  await tester.pumpAndSettle();
}

/// Opens the step-by-step cards that are still closed.
Future<void> _openFolds(WidgetTester tester) async {
  for (final slot in ['listen', 'think']) {
    final head = find.byKey(ValueKey('call.fold.$slot'));
    if (head.evaluate().isEmpty) continue;
    if (find.byKey(ValueKey('call.fold.$slot.body')).evaluate().isNotEmpty) {
      continue;
    }
    await tester.ensureVisible(head);
    await tester.tap(head);
    await tester.pumpAndSettle();
  }
}

Future<void> _switchTab(WidgetTester tester, Key tab) async {
  await tester.tap(find.byKey(tab));
  await tester.pumpAndSettle();
}

/// Known services keep the model and address behind 「高级」.
Future<void> _openAdvanced(WidgetTester tester, String slot) async {
  final tile = find.byKey(ValueKey('$slot.advanced'));
  await tester.ensureVisible(tile);
  await tester.tap(tile);
  await tester.pumpAndSettle();
}

Future<void> _openDropdown(WidgetTester tester, Key key) async {
  final finder = find.byKey(key);
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _closeDropdown(WidgetTester tester) async {
  await tester.tapAt(const Offset(4, 4));
  await tester.pumpAndSettle();
}

Future<void> _selectDropdown(
  WidgetTester tester,
  Key key,
  String option,
) async {
  await _openDropdown(tester, key);
  await tester.tap(find.text(option).last);
  await tester.pumpAndSettle();
}

Future<void> _configure(WidgetTester tester, String slot, String secret) async {
  final button = find.byKey(ValueKey('$slot.credentials'));
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
  final field = find.byKey(const ValueKey('credential.secret'));
  expect(field, findsOneWidget);
  await tester.enterText(field, secret);
  await tester.pump();
  await tester.tap(find.text('保存').last);
  await tester.pumpAndSettle();
}

TextField _textField(WidgetTester tester, Key key) =>
    tester.widget<TextField>(find.byKey(key));

String _visibleText(WidgetTester tester) => tester
    .widgetList<Text>(find.byType(Text))
    .map((text) => text.data ?? '')
    .join(' ');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('pipeline tabs only show the selected pipeline fields', (
    tester,
  ) async {
    await _openSettings(tester);
    // Two-tab selector replaces the old advanced fold and mode dropdown.
    expect(find.byKey(const ValueKey('pipeline.tabs')), findsOneWidget);
    expect(find.byKey(_tabIntegrated), findsOneWidget);
    expect(find.byKey(_tabCascaded), findsOneWidget);
    expect(find.text('高级：分步处理'), findsNothing);
    expect(find.text('语音模式'), findsNothing);
    // Default realtime: service, voice and key; the model waits behind 高级.
    expect(find.byKey(_providerKey), findsOneWidget);
    expect(find.byKey(_modelKey), findsNothing);
    expect(find.byKey(_voiceKey), findsOneWidget);
    expect(find.byKey(_keyKey), findsNothing);
    expect(find.byKey(_asrProviderKey), findsNothing);
    expect(find.byKey(_fastLlmProtocolKey), findsNothing);
    // No endpoint field, no redundant section heading or status card copy.
    expect(find.byKey(const ValueKey('实时模型.endpoint')), findsNothing);
    expect(find.text('WSS 服务地址'), findsNothing);
    expect(find.text('实时模型'), findsNothing);
    expect(find.text('实时语音'), findsNothing);
    expect(find.text('当前使用分步处理'), findsNothing);
    await _openAdvanced(tester, 'integrated');
    // Model and voice are closed dropdowns, not free-text fields.
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is DropdownButtonFormField<String> &&
            widget.key == _modelKey,
      ),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is DropdownButtonFormField<String> &&
            widget.key == _voiceKey,
      ),
      findsOneWidget,
    );
    expect(find.text('Qwen'), findsOneWidget);
    // In the dropdown and in the 模型与地址 summary.
    expect(find.text(IntegratedVoiceCatalog.qwenDefaultModel), findsWidgets);
    expect(find.text(IntegratedVoiceCatalog.qwenDefaultVoice), findsOneWidget);

    // Switching tabs swaps the fields entirely.
    await _switchTab(tester, _tabCascaded);
    expect(find.byKey(_asrProviderKey), findsOneWidget);
    expect(find.byKey(_fastLlmProtocolKey), findsOneWidget);
    // Speaking uses the reading voice, set on its own page.
    expect(find.byKey(_ttsProviderKey), findsNothing);
    expect(find.byKey(const ValueKey('call.readingVoice')), findsOneWidget);
    expect(find.byKey(_providerKey), findsNothing);
    expect(find.byKey(_modelKey), findsNothing);
    expect(find.byKey(_keyKey), findsNothing);

    await _switchTab(tester, _tabIntegrated);
    expect(find.byKey(_providerKey), findsOneWidget);
    expect(find.byKey(_keyKey), findsNothing);
    expect(find.byKey(_asrProviderKey), findsNothing);
    expect(find.byKey(_ttsProviderKey), findsNothing);
    // Realtime no longer carries a 「语音消息」 block of its own.
    expect(find.byKey(const ValueKey('call.readingVoice')), findsNothing);
  });

  testWidgets('switching away and back keeps a custom Volcengine setup', (
    tester,
  ) async {
    const custom = 'wss://volc.example/tts';
    await _openSettings(
      tester,
      initial: const VoiceConfiguration().copyWith(
        pipeline: VoicePipeline.cascaded,
        ttsProvider: SpeechProvider.volcengine,
        tts: const VoiceServiceConfiguration(
          endpoint: custom,
          voice: 'my_voice',
          resourceId: 'my-resource',
        ),
      ),
      speechOnly: true,
    );
    await _selectDropdown(tester, _ttsProviderKey, 'Gemini');
    await _selectDropdown(tester, _ttsProviderKey, '火山语音');
    final advanced = find.byKey(const ValueKey('TTS.advanced'));
    await tester.ensureVisible(advanced);
    await tester.tap(advanced);
    await tester.pumpAndSettle();
    final endpoint = tester.widget<TextField>(
      find.byKey(const ValueKey('TTS.endpoint')),
    );
    expect(endpoint.controller!.text, custom);
    expect(find.text('my_voice'), findsOneWidget);
  });

  testWidgets('Qwen catalog drives per-model default voices', (tester) async {
    await _openSettings(tester);
    await _openAdvanced(tester, 'integrated');
    await _openDropdown(tester, _modelKey);
    for (final model in IntegratedVoiceCatalog.models(
      IntegratedVoiceService.qwen,
    )) {
      expect(find.text(model), findsWidgets, reason: model);
    }
    await tester.tap(find.text(IntegratedVoiceCatalog.qwenV31Model).last);
    await tester.pumpAndSettle();
    expect(find.text(IntegratedVoiceCatalog.qwenV31Voice), findsOneWidget);
    // The 3.1 model only offers its 3.1 voice.
    await _openDropdown(tester, _voiceKey);
    expect(find.text(IntegratedVoiceCatalog.qwenV31Voice), findsWidgets);
    expect(find.text('longanlingxin'), findsNothing);
    await _closeDropdown(tester);

    await _selectDropdown(tester, _modelKey, 'qwen3.5-omni-flash-realtime');
    expect(find.text(IntegratedVoiceCatalog.qwenOmniVoice), findsOneWidget);
    await _openDropdown(tester, _voiceKey);
    expect(find.text(IntegratedVoiceCatalog.qwenOmniVoice), findsWidgets);
    expect(find.text(IntegratedVoiceCatalog.qwenV31Voice), findsNothing);
    await _closeDropdown(tester);

    await _selectDropdown(tester, _modelKey, 'qwen-audio-3.0-realtime-flash');
    expect(find.text(IntegratedVoiceCatalog.qwenDefaultVoice), findsOneWidget);
    await _openDropdown(tester, _voiceKey);
    for (final voice in [
      'longanqian',
      'longanlingxin',
      'longanlingxi',
      'longanxiaoxin',
      'longanlufeng',
    ]) {
      expect(find.text(voice), findsWidgets, reason: voice);
    }
    await _closeDropdown(tester);
  });

  testWidgets(
    'switching provider uses official defaults and its centrally saved key',
    (tester) async {
      await _openSettings(tester);
      expect(find.byType(TextField), findsNothing);
      await _openAdvanced(tester, 'integrated');

      await _selectDropdown(tester, _providerKey, 'OpenAI');
      expect(
        find.text(IntegratedVoiceCatalog.openaiDefaultModel),
        findsWidgets,
      );
      expect(
        find.text(IntegratedVoiceCatalog.openaiDefaultVoice),
        findsOneWidget,
      );
      expect(find.byKey(_keyKey), findsNothing);

      await _selectDropdown(tester, _providerKey, 'Gemini Live');
      expect(
        find.text(IntegratedVoiceCatalog.geminiDefaultModel),
        findsWidgets,
      );
      expect(
        find.text(IntegratedVoiceCatalog.geminiDefaultVoice),
        findsOneWidget,
      );

      await _selectDropdown(tester, _providerKey, 'StepFun');
      expect(
        find.text(IntegratedVoiceCatalog.stepfunDefaultModel),
        findsWidgets,
      );
      expect(
        find.text(IntegratedVoiceCatalog.stepfunDefaultVoice),
        findsOneWidget,
      );
      expect(find.text('WSS 服务地址'), findsNothing);

      // OpenAI's second model shares the catalog voices and keeps marin first.
      await _selectDropdown(tester, _providerKey, 'OpenAI');
      await _selectDropdown(tester, _modelKey, 'gpt-realtime-2.1');
      expect(
        find.text(IntegratedVoiceCatalog.openaiDefaultVoice),
        findsOneWidget,
      );

      // A provider switch saves that provider's official endpoint.
      await _selectDropdown(tester, _providerKey, 'StepFun');
      await _configure(tester, 'integrated', 'stepfun-key');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.byType(VoiceSettingsSheet), findsNothing);
      final saved = (await VoiceSettings().read())!;
      expect(saved.integratedProfile, IntegratedVoiceService.stepfun);
      expect(saved.integrated.endpoint, IntegratedVoiceCatalog.stepfunEndpoint);
      expect(
        saved.integrated.model,
        IntegratedVoiceCatalog.stepfunDefaultModel,
      );
      expect(
        saved.integrated.voice,
        IntegratedVoiceCatalog.stepfunDefaultVoice,
      );
      expect(saved.integrated.key, 'stepfun-key');
    },
  );

  testWidgets('saved model and voice outside the catalog stay selectable', (
    tester,
  ) async {
    const savedModel = 'qwen-audio-9.9-realtime-preview';
    const savedVoice = 'longan-custom';
    final initial = const VoiceConfiguration().copyWith(
      integrated: _builtIn(
        IntegratedVoiceService.qwen,
        model: savedModel,
        voice: savedVoice,
      ),
    );
    await _openSettings(tester, initial: initial);
    await _openAdvanced(tester, 'integrated');
    expect(find.text(savedModel), findsWidgets);
    expect(find.text(savedVoice), findsOneWidget);

    await _openDropdown(tester, _modelKey);
    expect(find.text(savedModel), findsWidgets);
    for (final model in IntegratedVoiceCatalog.models(
      IntegratedVoiceService.qwen,
    )) {
      expect(find.text(model), findsWidgets, reason: model);
    }
    await _closeDropdown(tester);

    await _openDropdown(tester, _voiceKey);
    expect(find.text(savedVoice), findsWidgets);
    await _closeDropdown(tester);
    await _selectDropdown(
      tester,
      _modelKey,
      IntegratedVoiceCatalog.qwenV31Model,
    );
    // Selecting a catalog model replaces the saved voice with its default.
    expect(find.text(IntegratedVoiceCatalog.qwenV31Voice), findsOneWidget);
    await _openDropdown(tester, _voiceKey);
    expect(find.text(savedVoice), findsNothing);
    await _closeDropdown(tester);
  });

  testWidgets('saving keeps the official endpoint, defaults and saved key', (
    tester,
  ) async {
    for (final provider in IntegratedVoiceService.values) {
      final defaults = VoiceConfiguration.integratedDefaults(provider);
      final initial = const VoiceConfiguration().copyWith(
        integratedProfile: provider,
        integrated: defaults.copyWith(key: 'saved-${provider.name}'),
      );
      await _openSettings(tester, initial: initial);
      expect(find.text('WSS 服务地址'), findsNothing, reason: provider.name);
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(
        find.byType(VoiceSettingsSheet),
        findsNothing,
        reason: provider.name,
      );
      final saved = (await VoiceSettings().read())!;
      expect(saved.integratedProfile, provider);
      expect(
        saved.integrated.endpoint,
        IntegratedVoiceCatalog.officialEndpoint(provider),
      );
      expect(saved.integrated.model, defaults.model);
      expect(saved.integrated.voice, defaults.voice);
      expect(saved.integrated.key, 'saved-${provider.name}');
      expect(saved.pipeline, VoicePipeline.integrated);
    }
  });

  testWidgets('historical custom endpoints are replaced by the official one', (
    tester,
  ) async {
    final initial = const VoiceConfiguration().copyWith(
      integrated: _builtIn(
        IntegratedVoiceService.qwen,
        endpoint: 'wss://voice.example.com/realtime',
        key: 'old-key',
      ),
    );
    await _openSettings(tester, initial: initial);
    expect(find.text('WSS 服务地址'), findsNothing);
    expect(find.textContaining('已改用官方地址'), findsOneWidget);
    // The key saved for the custom address is not silently reused.
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.byType(VoiceSettingsSheet), findsOneWidget);
    expect(find.textContaining('请检查服务地址'), findsOneWidget);
    await _configure(tester, 'integrated', 'replacement-key');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.byType(VoiceSettingsSheet), findsNothing);
    final saved = (await VoiceSettings().read())!;
    expect(saved.integrated.endpoint, IntegratedVoiceCatalog.qwenEndpoint);
    expect(saved.integrated.key, 'replacement-key');
    expect(saved.integrated.model, IntegratedVoiceCatalog.qwenDefaultModel);
    expect(saved.integrated.voice, IntegratedVoiceCatalog.qwenDefaultVoice);
  });

  testWidgets('saved cascaded pipeline opens on the step-by-step tab', (
    tester,
  ) async {
    await _openSettings(tester, initial: _validCascaded());
    // Everything is set up, so the cards start closed: one line each.
    expect(find.byKey(_asrProviderKey), findsNothing);
    expect(find.text('听 · 语音识别'), findsOneWidget);
    expect(find.text('想 · 对话模型'), findsOneWidget);
    expect(find.text('说 · 朗读的声音'), findsOneWidget);
    await _openFolds(tester);
    // Saved cascaded pipeline starts on tab 2 and hides the integrated fields.
    expect(find.byKey(_asrProviderKey), findsOneWidget);
    expect(find.byKey(_fastLlmProtocolKey), findsOneWidget);
    expect(find.byKey(const ValueKey('call.readingVoice')), findsOneWidget);
    expect(find.byKey(_providerKey), findsNothing);
    expect(find.byKey(_modelKey), findsNothing);
    expect(find.byKey(_keyKey), findsNothing);
    // No duplicate mode dropdown, status card or advanced heading.
    expect(find.text('语音模式'), findsNothing);
    expect(find.text('当前使用分步处理'), findsNothing);
    expect(find.text('高级：分步处理'), findsNothing);

    await _switchTab(tester, _tabIntegrated);
    expect(find.byKey(_providerKey), findsOneWidget);
    expect(find.byKey(_keyKey), findsNothing);
    expect(find.byKey(_asrProviderKey), findsNothing);
    expect(find.byKey(_ttsProviderKey), findsNothing);
  });

  testWidgets('a card missing its key opens by itself and says so', (
    tester,
  ) async {
    final initial = _validCascaded().copyWith(
      fastLlm: const VoiceServiceConfiguration(
        endpoint: 'https://example.com/v1/chat/completions',
        model: 'fast-model',
      ),
    );
    await _openSettings(tester, initial: initial);
    // Hearing is set up and stays closed; thinking has no key and opens.
    expect(find.byKey(const ValueKey('call.fold.listen.body')), findsNothing);
    expect(find.byKey(const ValueKey('call.fold.think.body')), findsOneWidget);
    expect(find.textContaining('还没配密钥'), findsWidgets);
    // Closing it is the user's call, and it stays closed.
    await tester.tap(find.byKey(const ValueKey('call.fold.think')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('call.fold.think.body')), findsNothing);
  });

  testWidgets('saving persists the selected tab pipeline', (tester) async {
    // Start integrated (tab 1) with valid cascaded settings; switching to tab 2
    // and saving must persist the cascaded pipeline.
    final initial = _validCascaded(pipeline: VoicePipeline.integrated).copyWith(
      integrated: _builtIn(IntegratedVoiceService.qwen, key: 'qwen-key'),
    );
    await _openSettings(tester, initial: initial);
    expect(find.byKey(_providerKey), findsOneWidget);
    await _switchTab(tester, _tabCascaded);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.byType(VoiceSettingsSheet), findsNothing);
    var saved = (await VoiceSettings().read())!;
    expect(saved.pipeline, VoicePipeline.cascaded);
    expect(saved.asr.key, 'speech-key');
    expect(saved.tts.key, 'speech-key');
    expect(saved.fastLlmConfiguration.key, 'llm-key');

    // The saved cascaded pipeline opens on tab 2; switching back to tab 1 and
    // saving must persist the integrated pipeline again.
    final stored = await const FlutterSecureStorage().readAll();
    await _openSettings(tester, initial: saved, storageValues: stored);
    expect(find.byKey(_providerKey), findsNothing);
    await _switchTab(tester, _tabIntegrated);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.byType(VoiceSettingsSheet), findsNothing);
    saved = (await VoiceSettings().read())!;
    expect(saved.pipeline, VoicePipeline.integrated);
    expect(saved.integrated.key, 'qwen-key');
  });

  testWidgets('English labels cover the tabs and integrated pipeline', (
    tester,
  ) async {
    await _openSettings(tester, language: 'en');
    // Tabs and integrated fields are bilingual; no hidden Chinese copy.
    expect(find.text('Realtime'), findsOneWidget);
    expect(find.text('Step by step'), findsOneWidget);
    expect(find.text('Service'), findsOneWidget);
    expect(find.text('Model'), findsNothing);
    expect(find.text('Model and address'), findsOneWidget);
    expect(find.text('Voice'), findsOneWidget);
    expect(find.text('API key'), findsNothing);
    expect(find.text('Set up'), findsOneWidget);
    expect(find.text('Calls'), findsOneWidget);
    expect(find.text('WSS endpoint'), findsNothing);
    expect(find.text('高级：分步处理'), findsNothing);
    expect(RegExp(r'[\u4e00-\u9fff]').hasMatch(_visibleText(tester)), isFalse);
  });

  testWidgets('English labels cover the step-by-step tab', (tester) async {
    await _openSettings(tester, initial: _validCascaded(), language: 'en');
    await _openFolds(tester);
    expect(find.text('Service'), findsOneWidget);
    expect(find.text('Speak · the reading voice'), findsOneWidget);
    expect(find.text('API protocol'), findsOneWidget);
    expect(find.text('Think · conversation model'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    expect(RegExp(r'[\u4e00-\u9fff]').hasMatch(_visibleText(tester)), isFalse);
  });

  testWidgets('the forebrain list uses English provider names in English', (
    tester,
  ) async {
    await _openSettings(tester, initial: _validCascaded(), language: 'en');
    await _openFolds(tester);
    await _openDropdown(tester, const ValueKey('fastLlm.provider'));
    for (final preset in modelPresets) {
      expect(find.text(preset.label('en')), findsWidgets, reason: preset.id);
    }
    expect(find.text('Zhipu GLM'), findsWidgets);
    expect(find.text('智谱 GLM'), findsNothing);
  });

  testWidgets(
    'forebrain presets reuse configured keys and preserve custom URLs',
    (tester) async {
      final initial = _validCascaded();
      await _openSettings(
        tester,
        initial: initial,
        storageValues: {
          ModelSettings.storageKey: jsonEncode({
            'endpoint': ModelPreset.byId('openai')!.endpoint,
            'model': 'text-model',
            'key': 'saved-model-secret',
          }),
        },
      );
      await _openFolds(tester);
      expect(find.text('服务'), findsOneWidget);
      expect(find.text('ASR'), findsNothing);
      expect(find.byKey(const ValueKey('ASR.endpoint')), findsNothing);
      expect(find.text('想 · 对话模型'), findsOneWidget);
      expect(find.text('快速前脑模型'), findsNothing);
      expect(
        _textField(tester, const ValueKey('fastLlm.endpoint')).controller!.text,
        initial.fastLlm.endpoint,
      );
      await _openDropdown(tester, const ValueKey('fastLlm.provider'));
      for (final preset in modelPresets) {
        expect(find.text(preset.name), findsWidgets, reason: preset.id);
      }
      await tester.tap(find.text('OpenAI').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('fastLlm.endpoint')), findsNothing);
      expect(find.byKey(const ValueKey('fastLlm.key')), findsNothing);
      expect(find.text('saved-model-secret'), findsNothing);
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.byType(VoiceSettingsSheet), findsNothing);
      final saved = (await VoiceSettings().read())!;
      expect(saved.fastLlm.endpoint, ModelPreset.byId('openai')!.endpoint);
      expect(saved.fastLlm.key, 'saved-model-secret');
      expect((await VoiceSettings().read())!.fastLlm.key, 'saved-model-secret');

      await _openSettings(tester, initial: initial);
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect((await VoiceSettings().read())!.fastLlm.key, initial.fastLlm.key);
      expect(
        (await VoiceSettings().read())!.fastLlm.endpoint,
        initial.fastLlm.endpoint,
      );
    },
  );

  testWidgets('an open voice page follows a brightness change', (tester) async {
    addTearDown(() => Nova.dark = false);
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await _openSettings(tester);
    ThemeData theme() => Theme.of(tester.element(find.byKey(_tabIntegrated)));
    Color? sheet() => tester
        .widget<Scaffold>(
          find.ancestor(
            of: find.byKey(_tabIntegrated),
            matching: find.byType(Scaffold),
          ),
        )
        .backgroundColor;
    expect(theme().brightness, Brightness.light);
    final light = sheet();
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pumpAndSettle();
    expect(theme().brightness, Brightness.dark);
    expect(sheet(), isNot(light));
    expect(tester.takeException(), isNull);
  });

  testWidgets('tabs and fields fit a narrow phone width', (tester) async {
    // The real phone dialog is about 310 logical pixels wide.
    await _openSettings(tester, surfaceSize: const Size(390, 844));
    expect(find.byKey(_tabIntegrated), findsOneWidget);
    expect(find.byKey(_tabCascaded), findsOneWidget);
    expect(find.text(_zhIntegratedTab), findsOneWidget);
    expect(find.text(_zhCascadedTab), findsOneWidget);
    // Long Qwen model ids must ellipsize instead of overflowing the row.
    await _openAdvanced(tester, 'integrated');
    await _openDropdown(tester, _modelKey);
    await tester.tap(find.text(IntegratedVoiceCatalog.qwenV31Model).last);
    await tester.pumpAndSettle();
    expect(find.text(IntegratedVoiceCatalog.qwenV31Voice), findsOneWidget);
    // Both tabs must fit without overflow at phone width.
    await _switchTab(tester, _tabCascaded);
    expect(find.byKey(_asrProviderKey), findsOneWidget);
    expect(find.byKey(_fastLlmProtocolKey), findsOneWidget);
    await _switchTab(tester, _tabIntegrated);
    expect(find.byKey(_providerKey), findsOneWidget);
  });

  testWidgets('ElevenLabs is never offered for recognition', (tester) async {
    await _openSettings(tester, initial: _validCascaded());
    await _switchTab(tester, _tabCascaded);
    await _openFolds(tester);
    await _openDropdown(tester, _asrProviderKey);
    expect(find.text('ElevenLabs'), findsNothing);
    await _closeDropdown(tester);
  });

  testWidgets('ElevenLabs reading voice saves its preset voice and key', (
    tester,
  ) async {
    await _openSettings(tester, initial: _validCascaded(), speechOnly: true);
    await _selectDropdown(tester, _ttsProviderKey, 'ElevenLabs');
    expect(find.text('Talia · 女声 · 温柔'), findsOneWidget);
    await _selectDropdown(
      tester,
      const ValueKey('TTS.voicePreset'),
      'Eldrin · 男声 · 沉稳',
    );
    await _openAdvanced(tester, 'TTS');
    expect(
      _textField(tester, const ValueKey('TTS.endpoint')).controller!.text,
      ElevenLabsCatalog.endpoint,
    );
    expect(
      _textField(tester, const ValueKey('TTS.model')).controller!.text,
      ElevenLabsCatalog.defaultModel,
    );
    await _configure(tester, 'TTS', 'xi-test-key');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    final saved = (await VoiceSettings().read())!;
    expect(saved.ttsProvider, SpeechProvider.elevenLabs);
    expect(saved.tts.voice, '6WwXjDDEMyNmFG95zycZ');
    expect(saved.tts.key, 'xi-test-key');
  });

  test('ElevenLabs refuses a voice id that is not a plain id', () {
    final config = _validCascaded().copyWith(
      ttsProvider: SpeechProvider.elevenLabs,
      tts: VoiceConfiguration.speechDefaults(
        SpeechProvider.elevenLabs,
        asr: false,
      ).copyWith(key: 'k', voice: '../voices'),
    );
    expect(config.validateTts, throwsA(isA<AgentFailure>()));
  });
}
