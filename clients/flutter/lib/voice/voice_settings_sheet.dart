import '../ui/motion.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../agent_core/model_client.dart';
import '../agent_core/model_presets.dart';
import '../local_models/local_model_catalog.dart';
import '../local_models/local_model_manager.dart';
import '../local_models/local_runtime.dart';
import '../local_models/offline_voice_auto_enable.dart';
import '../ui/components.dart' show NovaIconTile, NovaSection, NovaTile;
import '../ui/local_dialog.dart';
import '../ui/local_model_row.dart';
import '../ui/provider_credentials_sheet.dart';
import '../agent_core/provider_credentials.dart' show ProviderCredential;
import 'voice_settings.dart';
import '../ui/theme.dart';
import 'speech_player.dart';
import 'voice_provider_factory.dart' show voiceTtsAvailable;
import 'auto_read.dart';
import 'tts_failure_copy.dart';

/// A speech service's name as people know it.
String speechProviderLabel(
  SpeechProvider provider, {
  bool asr = false,
  String language = 'zh',
}) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  return switch (provider) {
    SpeechProvider.stepfun => 'StepFun',
    SpeechProvider.together => asr ? 'Together AI' : 'Together AI / Orpheus',
    SpeechProvider.togetherKokoro => 'Together AI / Kokoro',
    SpeechProvider.mistral => 'Mistral',
    SpeechProvider.groq => 'Groq',
    SpeechProvider.openRouter => 'OpenRouter',
    SpeechProvider.zhipu => asr ? 'Zhipu / GLM-ASR (≤30s)' : 'Zhipu / GLM-TTS',
    SpeechProvider.openaiCompatible => t('OpenAI 兼容', 'OpenAI-compatible'),
    SpeechProvider.siliconFlow => 'SiliconFlow',
    SpeechProvider.gemini => 'Gemini',
    SpeechProvider.volcengine => t('火山语音', 'Volcengine'),
    SpeechProvider.selfHosted => t('自部署服务', 'Self-hosted'),
    SpeechProvider.local => t('本地离线', 'On-device'),
    SpeechProvider.elevenLabs => 'ElevenLabs',
  };
}

/// A realtime voice service's name.
String integratedServiceLabel(IntegratedVoiceService provider) =>
    switch (provider) {
      IntegratedVoiceService.qwen => 'Qwen',
      IntegratedVoiceService.stepfun => 'StepFun',
      IntegratedVoiceService.openai => 'OpenAI',
      IntegratedVoiceService.gemini => 'Gemini Live',
    };

/// How a call is connected, as the 「通话」 page offers it.
enum CallMode {
  /// One realtime model listens and speaks.
  realtime,

  /// Recognition, the voice model, then speech, each its own service.
  stepwise,

  /// Stepwise with recognition and speech on this phone.
  offline,
}

/// The call mode [config] amounts to.
CallMode callModeOf(VoiceConfiguration config) =>
    config.pipeline == VoicePipeline.integrated
    ? CallMode.realtime
    : config.asrProvider == SpeechProvider.local &&
          config.ttsProvider == SpeechProvider.local
    ? CallMode.offline
    : CallMode.stepwise;

/// One line on what calls and read-aloud use now, for the services list:
/// `(calls, reading)`.
(String, String) voiceSummary(VoiceConfiguration? config, String language) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  if (config == null) {
    return (t('未设置', 'Not set up'), t('未设置', 'Not set up'));
  }
  final call = switch (callModeOf(config)) {
    CallMode.realtime => t(
      '${integratedServiceLabel(config.integratedProfile)} 实时',
      '${integratedServiceLabel(config.integratedProfile)} realtime',
    ),
    CallMode.offline =>
      config.localFastLlm
          ? t('本地离线 · 全程不联网', 'On-device · fully offline')
          : t('本地离线', 'On-device'),
    CallMode.stepwise => t(
      '分步 · ${speechProviderLabel(config.asrProvider, asr: true, language: language)}',
      'Step by step · ${speechProviderLabel(config.asrProvider, asr: true, language: language)}',
    ),
  };
  return (call, speechProviderLabel(config.ttsProvider, language: language));
}

Future<bool?> showVoiceSettings(
  BuildContext context,
  VoiceSettings settings, {
  bool dictationOnly = false,
  bool speechOnly = false,
  String language = 'zh',
  SpeechPlayer? speech,
}) async {
  final existing = await settings.readDraft();
  // Null where no on-device voice is offered (neither iOS nor Android).
  final localModels = await LocalRuntime.instance.manager();
  if (!context.mounted) return null;
  // A full page that slides up from the bottom: the provider, model, voice and
  // advanced fields need more room than a centred dialog gives them.
  final navigator = Navigator.of(context, rootNavigator: true);
  // Only themes between the caller and the root navigator are carried over;
  // the app theme itself stays live, so a brightness change while the page is
  // open restyles it.
  if (!navigator.mounted) return null;
  final themes = InheritedTheme.capture(from: context, to: navigator.context);
  final route = CupertinoPageRoute<bool>(
    fullscreenDialog: true,
    builder: (_) => themes.wrap(
      VoiceSettingsSheet(
        settings: settings,
        initial: existing,
        dictationOnly: dictationOnly,
        speechOnly: speechOnly,
        language: language,
        speech: speech,
        localModels: localModels,
      ),
    ),
  );
  final result = await navigator.push(route);
  await route.completed;
  return result;
}

class VoiceSettingsSheet extends StatefulWidget {
  const VoiceSettingsSheet({
    super.key,
    required this.settings,
    this.initial,
    this.dictationOnly = false,
    this.speechOnly = false,
    this.language = 'zh',
    this.speech,
    this.localModels,
  });

  /// Offers the offline voice pack (on-device recognition and synthesis).
  final LocalModelManager? localModels;

  /// Plays the voice preview; without it the sheet has no preview button.
  final SpeechPlayer? speech;
  final VoiceSettings settings;
  final VoiceConfiguration? initial;
  final bool dictationOnly;

  /// Only the speech service that plays voice messages.
  final bool speechOnly;
  final String language;
  @override
  State<VoiceSettingsSheet> createState() => _VoiceSettingsSheetState();
}

class _ServiceFields {
  _ServiceFields(VoiceServiceConfiguration config)
    : endpoint = TextEditingController(text: config.endpoint),
      model = TextEditingController(text: config.model),
      voice = TextEditingController(text: config.voice),
      credentialId = config.credentialId {
    endpoint.addListener(_endpointChanged);
  }
  final TextEditingController endpoint, model, voice;
  String? credentialId;
  final resourceId = TextEditingController();
  void _endpointChanged() {
    credentialId = null;
    resourceId.clear();
  }

  VoiceServiceConfiguration get value => VoiceServiceConfiguration(
    endpoint: endpoint.text,
    model: model.text,
    credentialId: credentialId,
    voice: voice.text,
    resourceId: resourceId.text,
  );
  void replace(VoiceServiceConfiguration config) {
    endpoint.text = config.endpoint;
    model.text = config.model;
    voice.text = config.voice;
    credentialId = null;
    resourceId.clear();
    credentialId = config.credentialId;
  }

  void dispose() {
    endpoint.removeListener(_endpointChanged);
    endpoint.dispose();
    model.dispose();
    voice.dispose();
    resourceId.dispose();
  }
}

class _VoiceSettingsSheetState extends State<VoiceSettingsSheet> {
  /// Key lookups by endpoint and id, and what each found; cleared after the
  /// key page closes.
  final _keyLookups = <String, Future<ProviderCredential?>>{};
  final _keysKnown = <String, ProviderCredential?>{};

  Future<ProviderCredential?> _lookupKey(String endpoint, String? id) {
    final lookup = '$endpoint\n${id ?? ''}';
    if (_keyLookups[lookup] case final running?) return running;
    late final Future<ProviderCredential?> future;
    future = widget.settings.credentials
        .resolve(endpoint, credentialId: id)
        .then(
          (found) {
            // Cleared meanwhile (a key saved or removed): this answer is
            // older than that change and is not kept.
            if (!identical(_keyLookups[lookup], future)) return found;
            _keysKnown[lookup] = found;
            // The cards' one-line summaries say it too.
            if (mounted) setState(() {});
            return found;
          },
          onError: (Object error, StackTrace stack) {
            // A failed read is asked again next time, not remembered.
            if (identical(_keyLookups[lookup], future)) {
              _keyLookups.remove(lookup);
            }
            return Future<ProviderCredential?>.error(error, stack);
          },
        );
    return _keyLookups[lookup] = future;
  }

  /// Whether the key for [endpoint] is missing; null until known.
  bool? _keyMissing(String endpoint, String? id) {
    if (endpoint.trim().isEmpty) return true;
    final lookup = '$endpoint\n${id ?? ''}';
    if (_keysKnown.containsKey(lookup)) return _keysKnown[lookup] == null;
    unawaited(_lookupKey(endpoint, id).then<void>((_) {}, onError: (_) {}));
    return null;
  }

  late VoiceConfiguration _draft;
  late final _ServiceFields _asr, _tts, _llm;
  final _byProvider = <(bool, SpeechProvider), VoiceServiceConfiguration>{};

  /// What recognition and speech were before 「本地离线」 was chosen, so
  /// going back to 「分步」 restores them.
  (
    SpeechProvider,
    VoiceServiceConfiguration,
    SpeechProvider,
    VoiceServiceConfiguration,
  )?
  _beforeOffline;
  ModelPreset? _forebrainPreset;
  bool _endpointRewritten = false;
  bool _saving = false;
  String? _error;

  /// The read-aloud switch was turned on with no voice able to speak.
  bool _autoReadNeedsVoice = false;
  String? _previewError;
  bool _resolvingPreview = false;
  static const _previewTag = 'voice-preview';
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  SpeechPlayer? get _speech => widget.speech;

  late var _asrInstalled = _installed(iosDefaultAsrId);
  late var _ttsInstalled = _installed(iosDefaultTtsId);
  late var _llmInstalled = iosLocalLlmIds.any(_installed);

  /// The on-device model conversations run on, once read.
  String? _chatLlm;

  /// The on-device model a call would answer with, or the one to download.
  String get _callLlm {
    final order = callLlmOrder(_chatLlm);
    return order.firstWhere(_installed, orElse: () => order.first);
  }

  /// Whether this phone can run the on-device voice model; where it cannot,
  /// 「这台手机」 is not offered for thinking at all.
  bool get _llmFits {
    final manager = widget.localModels;
    final model = manager?.catalog.find(_callLlm);
    // Voice calls think on the phone only on iOS; Android's chat models are not voice models.
    return model != null &&
        manager!.target == LocalModelTarget.ios &&
        model.runsOnIos &&
        model.iosFit(manager.ramBytes) != LocalModelFit.unsupported;
  }

  /// The cloud voice model this edit had before 「这台手机」 was picked, so
  /// picking 「云端模型」 again brings it back.
  (FastLlmProtocol, VoiceServiceConfiguration)? _cloudForebrain;

  /// A cloud model the user already has a key for, offered when the call
  /// has none of its own ([VoiceSettings.suggestedFastLlm]).
  (FastLlmProtocol, VoiceServiceConfiguration)? _suggestedForebrain;

  /// Rebuilds the provider menu when the fields are filled for the user.
  int _forebrainFilled = 0;
  StreamSubscription<LocalModelEvent>? _localEvents;

  bool _installed(String id) {
    try {
      return widget.localModels?.runnable(id) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Whether this device can run the voice pack at all; where it cannot, no
  /// download is offered.
  bool get _voicePackFits {
    final manager = widget.localModels;
    if (manager == null) return false;
    return [iosDefaultAsrId, iosDefaultTtsId].every((id) {
      final model = manager.catalog.find(id);
      return model != null &&
          manager.runsHere(model) &&
          model.iosFit(manager.ramBytes) != LocalModelFit.unsupported;
    });
  }

  /// The pack's download row, while either half is missing.
  List<Widget> _voicePackOffer() =>
      _asrInstalled && _ttsInstalled || !_voicePackFits
      ? const []
      : [
          NovaSection(
            surface: Nova.sheetCell,
            margin: const EdgeInsets.only(top: 12),
            children: [
              LocalModelRow.voicePack(
                widget.localModels!,
                language: widget.language,
              ),
            ],
          ),
        ];

  /// The slot is set to on-device but its model is not on the phone (it was
  /// deleted): kept for display, never saved as the provider in use.
  bool _localMissing({required bool asr}) => asr
      ? _draft.asrProvider == SpeechProvider.local && !_asrInstalled
      : _draft.ttsProvider == SpeechProvider.local && !_ttsInstalled;

  /// The on-device slots this page saves and shows.
  bool get _savesAsr =>
      widget.dictationOnly ||
      (!widget.speechOnly && _draft.pipeline == VoicePipeline.cascaded);

  /// Calls in realtime never speak with the reading voice.
  bool get _savesTts =>
      !widget.dictationOnly &&
      (widget.speechOnly || _draft.pipeline == VoicePipeline.cascaded);

  String get _missingLlmMessage => t(
    '本地模型还没装好。下载完成后才能保存，或改用云端模型。',
    'The on-device model is not on this phone yet. Download it before saving, or use a cloud model.',
  );

  String get _missingSaveMessage => t(
    '离线语音还没装好。下载完成后才能保存，或换一个语音服务。',
    'The offline voice is not on this phone yet. Download it before saving, or choose another service.',
  );

  /// On-device recognition or synthesis has no address, key or voice to set.
  Widget _localNote({required bool asr}) => _localMissing(asr: asr)
      ? Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(
            t(
              '离线语音还没装好，下载后才能用。',
              'The offline voice is not on this phone yet. Download it to use it.',
            ),
            key: ValueKey(asr ? 'ASR.localMissing' : 'TTS.localMissing'),
            style: NovaText.caption.copyWith(color: Nova.red),
          ),
        )
      : const SizedBox.shrink();
  SpeechPhase get _previewPhase =>
      _speech?.tag == _previewTag ? _speech!.phase : SpeechPhase.idle;

  void _speechChanged() {
    if (mounted) setState(() {});
  }

  void _clearPreviewError() {
    if (mounted && _previewError != null) {
      setState(() => _previewError = null);
    }
  }

  /// Plays the form as it stands (unsaved). The key is looked up for the
  /// draft's own address, so a saved key is never sent somewhere else.
  Future<void> _preview() async {
    final speech = _speech;
    if (speech == null || _resolvingPreview) return;
    if (_previewPhase != SpeechPhase.idle) {
      await speech.stop();
      return;
    }
    setState(() {
      _previewError = null;
      _resolvingPreview = true;
    });
    VoiceConfiguration config;
    try {
      config = await widget.settings.resolveSpeechDraft(
        _draft.copyWith(tts: _tts.value),
      );
    } catch (_) {
      _resolvingPreview = false;
      if (mounted) {
        setState(
          () => _previewError = t(
            '请先填写完整的服务地址、模型和音色，并配置密钥',
            'Fill in the service address, model and voice, and configure the key first',
          ),
        );
      }
      return;
    }
    _resolvingPreview = false;
    // Closed while the key was looked up: nothing may start playing now.
    if (!mounted) return;
    final result = await speech.speak(
      _previewTag,
      t('你好，这是语音试听。', 'Hello, this is a voice preview.'),
      config: config,
    );
    if (!mounted) return;
    final message = switch (result.outcome) {
      SpeechOutcome.completed || SpeechOutcome.stopped => null,
      SpeechOutcome.inUse => t(
        '正在通话或语音输入，暂时无法试听',
        'Audio is in use by a call or dictation',
      ),
      SpeechOutcome.unavailable => t(
        '这个服务暂不支持语音合成，请检查服务和模型',
        'This service cannot synthesize speech; check the service and model',
      ),
      SpeechOutcome.failed => switch (result.code) {
        'tts_http_failed' || 'speech_http_failed' => t(
          '服务拒绝了请求，请检查密钥、模型和音色',
          'The service rejected the request; check the key, model and voice',
        ),
        'audio_unavailable' ||
        'audio_stopped' ||
        'audio_stalled' => t('无法播放音频，请稍后重试', 'Could not play audio; try again'),
        final code =>
          ttsFailureText(code, t) ??
              t(
                '试听没出声，检查一下服务地址、网络和密钥。',
                'No sound came through. Check the address, network and key.',
              ),
      },
    };
    setState(() => _previewError = message);
  }

  /// The voice control with the preview button beside it (TTS only).
  Widget _beside(String title, Widget field, {bool enabled = true}) {
    if (title != 'TTS' || _speech == null || !enabled) return field;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(child: field),
            const SizedBox(width: 8),
            _previewButton(),
          ],
        ),
        if (_previewError != null) _previewNotice(),
      ],
    );
  }

  Widget _previewNotice() => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Semantics(
      liveRegion: true,
      child: Text(
        _previewError!,
        key: const ValueKey('TTS.previewError'),
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      ),
    ),
  );

  Widget _previewButton() => Semantics(
    button: true,
    label: _previewPhase == SpeechPhase.idle
        ? t('试听音色', 'Preview voice')
        : t('停止试听', 'Stop preview'),
    child: ExcludeSemantics(
      child: OutlinedButton.icon(
        key: const ValueKey('TTS.preview'),
        onPressed: _saving ? null : _preview,
        icon: NovaSwitcher.icon(
          child: _previewPhase == SpeechPhase.loading
              ? const RepaintBoundary(
                  key: ValueKey(#loading),
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              : Icon(
                  _previewPhase == SpeechPhase.idle
                      ? LucideIcons.play
                      : LucideIcons.square,
                  key: ValueKey(_previewPhase == SpeechPhase.idle),
                  size: 16,
                ),
        ),
        label: Text(
          _previewPhase == SpeechPhase.idle
              ? t('试听', 'Preview')
              : t('停止', 'Stop'),
        ),
      ),
    ),
  );

  @override
  void initState() {
    super.initState();
    unawaited(AutoRead.load());
    final initial =
        widget.initial ?? VoiceConfiguration.defaults(widget.language);
    final provider = initial.integratedProfile;
    // The integrated service only talks to the provider's official endpoint.
    // Historical custom endpoints are replaced instead of shown or kept.
    final endpoint = IntegratedVoiceCatalog.officialEndpoint(provider);
    _endpointRewritten =
        initial.integrated.endpoint.trim().isNotEmpty &&
        initial.integrated.endpoint.trim() != endpoint;
    final savedModel = initial.integrated.model.trim();
    final model = savedModel.isEmpty
        ? IntegratedVoiceCatalog.defaultModel(provider)
        : savedModel;
    final savedVoice = initial.integrated.voice.trim();
    final voice = savedVoice.isEmpty
        ? IntegratedVoiceCatalog.defaultVoice(provider, model)
        : savedVoice;
    _draft = initial.copyWith(
      integrated: initial.integrated.copyWith(
        endpoint: endpoint,
        model: model,
        voice: voice,
      ),
    );
    _asr = _ServiceFields(_draft.asr);
    _tts = _ServiceFields(_draft.tts);
    _llm = _ServiceFields(_draft.fastLlm);
    // A failed test is about the form as it was; editing it clears that.
    for (final field in [_tts.endpoint, _tts.model, _tts.voice]) {
      field.addListener(_clearPreviewError);
    }
    _forebrainPreset = ModelPreset.forEndpoint(_draft.fastLlm.endpoint);
    _speech?.addListener(_speechChanged);
    _opened = _edited;
    if (_draft.localFastLlm || _draft.fastLlm.endpoint.trim().isEmpty) {
      unawaited(_suggestForebrain());
    }
    unawaited(
      widget.settings.chatLocalLlm().then((id) {
        if (mounted && id != null) setState(() => _chatLlm = id);
      }),
    );
    // A pack finishing its download here becomes selectable right away.
    _localEvents = widget.localModels?.events.listen((event) {
      if (event is! LocalModelStateEvent || !mounted) return;
      final llm = iosLocalLlmIds.any(_installed);
      final arrived = llm && !_llmInstalled;
      // Another model landing can also change which one is named.
      if (llm != _llmInstalled || iosLocalLlmIds.contains(event.id)) {
        setState(() => _llmInstalled = llm);
        if (arrived) unawaited(_adoptLocalForebrain());
      }
      final asr = _installed(iosDefaultAsrId),
          tts = _installed(iosDefaultTtsId);
      if (asr != _asrInstalled || tts != _ttsInstalled) {
        setState(() {
          _asrInstalled = asr;
          _ttsInstalled = tts;
          if (_error == _missingSaveMessage &&
              !_localMissing(asr: true) &&
              !_localMissing(asr: false)) {
            _error = null;
          }
        });
      }
    });
  }

  /// The page as opened; the reading voice is refreshed in it after it is
  /// changed on its own page, so only this page's edits count as unsaved.
  late VoiceConfiguration _opened;
  VoiceConfiguration get _edited => _draft.copyWith(
    integrated: _draft.integrated.copyWith(
      endpoint: IntegratedVoiceCatalog.officialEndpoint(
        _draft.integratedProfile,
      ),
      key: '',
    ),
    asr: _asr.value,
    tts: _tts.value,
    fastLlm: _llm.value,
  );

  @override
  void dispose() {
    unawaited(_localEvents?.cancel());
    _speech?.removeListener(_speechChanged);
    // A preview never outlives the page that started it.
    if (_speech?.tag == _previewTag) unawaited(_speech!.stop());
    for (final fields in [_asr, _tts, _llm]) {
      fields.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if ((_savesAsr && _localMissing(asr: true)) ||
        (_savesTts && _localMissing(asr: false)) ||
        (!widget.dictationOnly &&
            !widget.speechOnly &&
            _draft.localFastLlm &&
            !_llmInstalled)) {
      setState(
        () => _error =
            (_savesAsr && _localMissing(asr: true)) ||
                (_savesTts && _localMissing(asr: false))
            ? _missingSaveMessage
            : _missingLlmMessage,
      );
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (widget.dictationOnly) {
        await widget.settings.saveAsr(
          provider: _draft.asrProvider,
          asr: _asr.value,
        );
      } else if (widget.speechOnly) {
        await widget.settings.saveTts(
          provider: _draft.ttsProvider,
          tts: _tts.value,
        );
      } else {
        await widget.settings.save(await _callConfiguration());
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error =
            error is AgentFailure &&
                (error.code == 'invalid_voice_settings' ||
                    error.code == 'invalid_model_settings')
            ? t(
                '请检查服务地址和模型，并到「配置密钥」检查密钥。地址须使用 HTTPS/WSS（本机开发地址除外），不能含查询参数、账号或片段。',
                'Check the service address and model, and configure credentials in Model provider. Use HTTPS/WSS (except local development), without query parameters, account information or fragments.',
              )
            : t(
                '无法安全保存语音设置，请稍后重试。',
                'Could not securely save voice settings. Please try again.',
              );
      });
    }
  }

  /// What the Calls page saves. Realtime leaves recognition and speech as
  /// they were; outside on-device mode the reading voice is whatever the
  /// 「朗读」 page last saved, so this page never undoes it.
  Future<VoiceConfiguration> _callConfiguration() async {
    final mode = callModeOf(_draft);
    var config = _edited;
    if (mode == CallMode.realtime) {
      config = config.copyWith(
        asrProvider: _opened.asrProvider,
        asr: _opened.asr,
      );
    }
    if (mode != CallMode.offline) {
      final reading = await widget.settings.readDraft() ?? _opened;
      config = config.copyWith(
        ttsProvider: reading.ttsProvider,
        tts: reading.tts,
      );
    }
    return config;
  }

  bool get _offersOffline =>
      _voicePackFits ||
      (_asrInstalled && _ttsInstalled) ||
      callModeOf(_draft) == CallMode.offline;

  /// Switches recognition or speech to [value], keeping what the provider
  /// being left had for a switch back within this edit.
  void _switchProvider(SpeechProvider value, {required bool asr}) {
    final selected = asr ? _draft.asrProvider : _draft.ttsProvider;
    if (value == selected) return;
    final fields = asr ? _asr : _tts;
    _byProvider[(asr, selected)] = fields.value;
    final earlier = _byProvider[(asr, value)];
    fields.replace(
      earlier ?? VoiceConfiguration.speechDefaults(value, asr: asr),
    );
    if (earlier != null) fields.resourceId.text = earlier.resourceId;
    if (!asr && value != SpeechProvider.local) _cloudTts = value;
    _draft = asr
        ? _draft.copyWith(asrProvider: value)
        : _draft.copyWith(ttsProvider: value);
  }

  /// The cloud voice offered when reading leaves the phone's own.
  late SpeechProvider _cloudTts =
      widget.initial?.ttsProvider != null &&
          widget.initial!.ttsProvider != SpeechProvider.local
      ? widget.initial!.ttsProvider
      : SpeechProvider.gemini;

  void _selectMode(CallMode mode) {
    final current = callModeOf(_draft);
    if (current == mode) return;
    setState(() {
      if (mode != CallMode.offline && _draft.localFastLlm) _thinkInCloud();
      switch (mode) {
        case CallMode.realtime:
          _draft = _draft.copyWith(pipeline: VoicePipeline.integrated);
        case CallMode.stepwise:
          final bothLocal =
              _draft.asrProvider == SpeechProvider.local &&
              _draft.ttsProvider == SpeechProvider.local;
          _draft = _draft.copyWith(pipeline: VoicePipeline.cascaded);
          // Both halves still on the phone would read as on-device again.
          if (current != CallMode.offline && !bothLocal) return;
          final before = _beforeOffline;
          _beforeOffline = null;
          if (before != null &&
              (before.$1 != SpeechProvider.local ||
                  before.$3 != SpeechProvider.local)) {
            _draft = _draft.copyWith(
              asrProvider: before.$1,
              ttsProvider: before.$3,
            );
            _asr.replace(before.$2);
            _asr.resourceId.text = before.$2.resourceId;
            _tts.replace(before.$4);
            _tts.resourceId.text = before.$4.resourceId;
          } else {
            // Nothing to go back to: recognition moves to a cloud service,
            // speech stays on the phone.
            _switchProvider(SpeechProvider.gemini, asr: true);
          }
        case CallMode.offline:
          if (_draft.asrProvider != SpeechProvider.local ||
              _draft.ttsProvider != SpeechProvider.local) {
            _beforeOffline = (
              _draft.asrProvider,
              _asr.value,
              _draft.ttsProvider,
              _tts.value,
            );
          }
          _draft = _draft.copyWith(pipeline: VoicePipeline.cascaded);
          _switchProvider(SpeechProvider.local, asr: true);
          _switchProvider(SpeechProvider.local, asr: false);
      }
    });
  }

  static const _modeKeys = {
    CallMode.realtime: 'pipeline.tab.integrated',
    CallMode.stepwise: 'pipeline.tab.cascaded',
    CallMode.offline: 'pipeline.tab.offline',
  };

  Widget _modeTab(CallMode value, String label) {
    final mode = callModeOf(_draft);
    // On-device is step by step with both ends on the phone: its switch is
    // under the 分步 tab, not a tab of its own.
    final selected = value == CallMode.realtime
        ? mode == CallMode.realtime
        : mode != CallMode.realtime;
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        inMutuallyExclusiveGroup: true,
        child: GestureDetector(
          key: ValueKey(_modeKeys[value]!),
          behavior: HitTestBehavior.opaque,
          onTap: _saving || selected ? null : () => _selectMode(value),
          child: AnimatedContainer(
            duration: NovaMotion.quick,
            constraints: const BoxConstraints(minHeight: 40),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            // The chosen mode is a raised thumb on the inset track: lighter
            // than the track in both palettes.
            decoration: BoxDecoration(
              color: !selected
                  ? Colors.transparent
                  : Nova.dark
                  ? Nova.separator
                  : Nova.page,
              borderRadius: BorderRadius.circular(NovaRadius.control),
            ),
            child: Text(
              label,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: selected ? Nova.text : Nova.secondary,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Realtime or step by step. Only the chosen way's fields show below.
  Widget _modeTabs() => Container(
    key: const ValueKey('pipeline.tabs'),
    padding: const EdgeInsets.all(3),
    decoration: BoxDecoration(
      color: Nova.inset,
      borderRadius: BorderRadius.circular(NovaRadius.panel - 1),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _modeTab(CallMode.realtime, t('实时', 'Realtime')),
        const SizedBox(width: 4),
        _modeTab(CallMode.stepwise, t('分步', 'Step by step')),
      ],
    ),
  );

  /// Step by step with every step this phone can run kept on it: a switch at
  /// the top of 分步, lit while it is on.
  Widget _offlineCard() {
    final on = callModeOf(_draft) == CallMode.offline;
    return Semantics(
      container: true,
      toggled: on,
      child: Material(
        color: on ? Nova.wash : Nova.sheetCell,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(NovaRadius.panel),
          side: BorderSide(
            color: on ? Nova.accent : Nova.separator,
            width: on ? 1.2 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const ValueKey('pipeline.tab.offline'),
          onTap: _saving
              ? null
              : () => _selectMode(on ? CallMode.stepwise : CallMode.offline),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
            child: Row(
              children: [
                Icon(
                  LucideIcons.smartphone,
                  size: 20,
                  color: on ? Nova.accentInk : Nova.secondary,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        t('本地语音', 'On-device voice'),
                        style: TextStyle(
                          color: on ? Nova.accentInk : Nova.text,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        on
                            ? _modeCaption(CallMode.offline)
                            : t(
                                '声音只在本机处理，不上传',
                                'When on, your voice stays on this phone',
                              ),
                        style: TextStyle(
                          color: on ? Nova.accentInk : Nova.secondary,
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ),
                ),
                ExcludeSemantics(
                  child: Switch.adaptive(
                    value: on,
                    onChanged: _saving
                        ? null
                        : (value) => _selectMode(
                            value ? CallMode.offline : CallMode.stepwise,
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _modeCaption(CallMode mode) => switch (mode) {
    CallMode.realtime => t(
      '一个模型直接听、直接说，回得最快。',
      'One model listens and speaks: the quickest replies.',
    ),
    CallMode.stepwise => t(
      '先把你的话转成文字，交给对话模型，再念出来。三步可以用不同的服务。',
      'Your words become text for the voice model, and its reply is read aloud. Each step can use a different service.',
    ),
    CallMode.offline =>
      _draft.localFastLlm
          ? t('断网也能打', 'Works without a network')
          : _llmFits && !_llmInstalled
          ? t(
              '声音不上传。下载本地模型后断网也能打',
              'Your voice stays here. Download the on-device model to call offline',
            )
          : t(
              '识别和朗读在手机上，声音不上传',
              'Recognition and reading aloud stay here; your voice is not uploaded',
            ),
  };

  Widget _section(String title) => Padding(
    padding: const EdgeInsets.only(top: 20, bottom: 10),
    child: Text(title, style: Theme.of(context).textTheme.titleSmall),
  );

  Widget _voicePreset(
    String title,
    _ServiceFields fields,
    List<(String, String, String)> presets,
  ) {
    const custom = '';
    final current = presets.any((p) => p.$1 == fields.voice.text)
        ? fields.voice.text
        : custom;
    return DropdownButtonFormField<String>(
      borderRadius: BorderRadius.circular(NovaRadius.panel),
      dropdownColor: Nova.inset,
      key: ValueKey('$title.voicePreset'),
      isExpanded: true,
      initialValue: current,
      decoration: InputDecoration(labelText: t('音色', 'Voice')),
      items: [
        for (final (id, zh, en) in presets)
          DropdownMenuItem(value: id, child: Text(t(zh, en))),
        DropdownMenuItem(value: custom, child: Text(t('自定义…', 'Custom…'))),
      ],
      onChanged: _saving
          ? null
          : (value) => setState(
              () => fields.voice.text = value == custom ? '' : value!,
            ),
    );
  }

  Widget _credentialControl(
    String slot,
    String endpoint, {
    String? credentialId,
    bool optional = false,
    String? note,
    String? fallback,
    required ValueChanged<String> onConfigured,
  }) {
    final lookup = '$endpoint\n${credentialId ?? ''}';
    final known = _keysKnown.containsKey(lookup);
    return FutureBuilder(
      // One lookup per key, kept across rebuilds: a keystroke elsewhere on the
      // page must not drop the status back to "checking".
      future: endpoint.trim().isEmpty
          ? Future.value(null)
          : _lookupKey(endpoint, credentialId),
      initialData: _keysKnown[lookup],
      builder: (context, snapshot) {
        final done = known || snapshot.connectionState == ConnectionState.done;
        final configured = snapshot.hasData;
        final missing = done && !snapshot.hasError && !configured && !optional;
        final color = configured
            ? Nova.ok
            : missing
            ? Nova.amber
            : Nova.secondary;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  configured ? LucideIcons.circleCheck : LucideIcons.keyRound,
                  size: 16,
                  color: color,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      !done
                          ? t('正在读取密钥…', 'Checking the key…')
                          : snapshot.hasError
                          ? t('密钥读取失败，请重试', 'Could not read the key')
                          : configured
                          ? t('密钥已配置', 'Key configured')
                          : optional
                          ? t('可以不填密钥', 'A key is optional')
                          : t('还没配密钥', 'No key yet'),
                      style: Theme.of(
                        context,
                      ).textTheme.bodySmall?.copyWith(color: color),
                    ),
                  ),
                ),
                TextButton(
                  key: ValueKey('$slot.credentials'),
                  onPressed: _saving || endpoint.trim().isEmpty
                      ? null
                      : () async {
                          try {
                            final id = await showProviderCredentials(
                              context,
                              widget.settings.credentials,
                              modelSettings: widget.settings.modelSettings,
                              endpoint: endpoint,
                              credentialId: credentialId,
                              language: widget.language,
                              onChanged: widget
                                  .settings
                                  .modelSettings
                                  .refreshApiKeyProjection,
                            );
                            _keyLookups.clear();
                            _keysKnown.clear();
                            if (!mounted) return;
                            if (id == null) {
                              setState(() {});
                            } else {
                              setState(() {
                                onConfigured(id);
                                _error = null;
                              });
                            }
                          } catch (_) {
                            if (mounted) {
                              setState(
                                () => _error = t(
                                  '无法读取模型服务配置，请稍后重试。',
                                  'Could not read provider settings. Try again.',
                                ),
                              );
                            }
                          }
                        },
                  child: Text(
                    configured ? t('更换', 'Change') : t('去配置', 'Set up'),
                  ),
                ),
              ],
            ),
            if (note != null)
              Padding(
                padding: const EdgeInsets.only(left: 22),
                child: Text(note, style: Theme.of(context).textTheme.bodySmall),
              ),
            if (fallback != null && missing)
              Container(
                key: ValueKey('$slot.fallback'),
                margin: const EdgeInsets.only(top: 6),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: Nova.amber.withValues(alpha: .12),
                  borderRadius: BorderRadius.circular(NovaRadius.control),
                ),
                child: Text(fallback, style: NovaText.caption),
              ),
          ],
        );
      },
    );
  }

  /// One service's fields. Known services keep their official address and
  /// default model behind 「高级」; a self-hosted or compatible service
  /// ([custom]) asks for them up front.
  Widget _fields(
    String title,
    _ServiceFields fields, {
    bool custom = false,
    bool endpoint = true,
    bool websocket = false,
    bool model = true,
    bool voice = false,
    bool optionalKey = false,
    bool optionalVoice = false,
    bool resourceId = false,
    List<(String, String, String)> voicePresets = const [],
    String? keyNote,
    String? fallback,
  }) {
    final endpointField = !endpoint
        ? null
        : TextField(
            controller: fields.endpoint,
            enabled: !_saving,
            key: ValueKey('$title.endpoint'),
            onChanged: (_) => setState(() {}),
            autocorrect: false,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: websocket
                  ? t('服务地址（WSS）', 'Address (WSS)')
                  : t('服务地址', 'Address'),
            ),
          );
    final modelField = !model
        ? null
        : TextField(
            controller: fields.model,
            enabled: !_saving,
            key: ValueKey('$title.model'),
            // The folded row names the model; keep it current.
            onChanged: (_) => setState(() {}),
            autocorrect: false,
            decoration: InputDecoration(labelText: t('模型', 'Model')),
          );
    final resourceField = !resourceId
        ? null
        : TextField(
            controller: fields.resourceId,
            enabled: !_saving,
            key: ValueKey('$title.resourceId'),
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            decoration: InputDecoration(
              labelText: 'Resource ID',
              helperText: t(
                '留空时沿用已保存的值，没有则用默认值',
                'Leave blank to keep the saved value, or use the default',
              ),
            ),
          );
    final advanced = <Widget>[
      if (!custom) ?endpointField,
      if (!custom) ?modelField,
      ?resourceField,
    ];
    final items = <Widget>[
      if (custom) ?endpointField,
      if (custom) ?modelField,
      if (voice && voicePresets.isNotEmpty)
        _beside(title, _voicePreset(title, fields, voicePresets)),
      if (voice &&
          (voicePresets.isEmpty ||
              !voicePresets.any((p) => p.$1 == fields.voice.text)))
        _beside(
          title,
          TextField(
            controller: fields.voice,
            enabled: !_saving,
            key: ValueKey('$title.voice'),
            autocorrect: false,
            decoration: InputDecoration(
              labelText: optionalVoice
                  ? t('音色（可留空）', 'Voice (optional)')
                  : t('音色', 'Voice'),
            ),
          ),
          // The preset menu already carries the button; its custom field
          // below it must not add a second one.
          enabled: voicePresets.isEmpty,
        ),
      // A service without a voice field (self-hosted) still previews.
      if (!voice && title == 'TTS' && _speech != null) ...[
        Align(alignment: Alignment.centerLeft, child: _previewButton()),
        if (_previewError != null) _previewNotice(),
      ],
      _credentialControl(
        title,
        fields.endpoint.text,
        credentialId: fields.credentialId,
        optional: optionalKey,
        note: keyNote,
        fallback: fallback,
        onConfigured: (id) => fields.credentialId = id,
      ),
      _advanced(
        title,
        advanced,
        summary: _addressSummary(fields, model: model && !custom),
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var index = 0; index < items.length; index++) ...[
          if (index > 0) const SizedBox(height: 12),
          items[index],
        ],
      ],
    );
  }

  String get _thinkTitle => t('对话模型', 'Conversation model');

  /// What most people never change, folded inside the service it belongs
  /// to: one line with the model in use; the address shows once unfolded.
  Widget _advanced(String slot, List<Widget> fields, {String? summary}) =>
      fields.isEmpty
      ? const SizedBox.shrink()
      : Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            key: ValueKey('$slot.advanced'),
            tilePadding: EdgeInsets.zero,
            childrenPadding: const EdgeInsets.only(bottom: 4),
            title: Row(
              children: [
                Text(
                  t('模型与地址', 'Model and address'),
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    summary ?? t('默认', 'Default'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: Nova.secondary),
                  ),
                ),
              ],
            ),
            children: [
              for (final field in fields) ...[
                field,
                const SizedBox(height: 12),
              ],
            ],
          ),
        );

  /// The model in use, or null to show 「默认」; the address shows unfolded.
  /// A service whose model sits outside the fold (custom) names its host.
  String? _addressSummary(_ServiceFields fields, {bool model = true}) {
    if (model) {
      final name = fields.model.text.trim();
      return name.isEmpty ? null : name;
    }
    final address = fields.endpoint.text.trim();
    if (address.isEmpty) return null;
    final host = Uri.tryParse(address)?.host ?? '';
    return host.isEmpty ? address : host;
  }

  Widget _speechSelector({required bool asr, bool includeLocal = true}) {
    final selected = asr ? _draft.asrProvider : _draft.ttsProvider;
    String label(SpeechProvider value) =>
        speechProviderLabel(value, asr: asr, language: widget.language);
    final recommended = VoiceConfiguration.recommendedAsr(widget.language);
    return DropdownButtonFormField<SpeechProvider>(
      borderRadius: BorderRadius.circular(NovaRadius.panel),
      dropdownColor: Nova.inset,
      key: ValueKey(asr ? 'asr.provider' : 'tts.provider'),
      initialValue: selected,
      isExpanded: true,
      decoration: InputDecoration(labelText: t('服务', 'Service')),
      items: [
        for (final value in [
          // Offered first once installed: free and offline. A saved choice
          // stays listed either way.
          if (includeLocal &&
              ((asr ? _asrInstalled : _ttsInstalled) ||
                  selected == SpeechProvider.local))
            SpeechProvider.local,
          SpeechProvider.gemini,
          SpeechProvider.volcengine,
          SpeechProvider.stepfun,
          SpeechProvider.zhipu,
          SpeechProvider.siliconFlow,
          SpeechProvider.openRouter,
          if (asr) SpeechProvider.groq,
          if (asr) SpeechProvider.mistral,
          SpeechProvider.together,
          if (!asr) SpeechProvider.togetherKokoro,
          if (!asr) SpeechProvider.elevenLabs,
          SpeechProvider.openaiCompatible,
          SpeechProvider.selfHosted,
        ])
          DropdownMenuItem(
            value: value,
            // A quiet word after the name, no badge: the one that hears this
            // language best.
            child: asr && value == recommended
                ? Text.rich(
                    TextSpan(
                      text: label(value),
                      children: [
                        TextSpan(
                          text: '  ${t('推荐', 'Recommended')}',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: Nova.secondary),
                        ),
                      ],
                    ),
                    key: const ValueKey('asr.recommended'),
                  )
                : Text(label(value)),
          ),
      ],
      onChanged: _saving
          ? null
          : (value) {
              if (value == null || value == selected) return;
              setState(() => _switchProvider(value, asr: asr));
            },
    );
  }

  bool _customService(SpeechProvider provider) =>
      provider == SpeechProvider.selfHosted ||
      provider == SpeechProvider.openaiCompatible;

  List<Widget> _asrFields() => [
    _speechSelector(asr: true),
    if (_draft.asrProvider == SpeechProvider.local)
      _localNote(asr: true)
    else ...[
      const SizedBox(height: 12),
      _fields(
        'ASR',
        _asr,
        custom: _customService(_draft.asrProvider),
        websocket:
            _draft.asrProvider == SpeechProvider.selfHosted ||
            _draft.asrProvider == SpeechProvider.volcengine,
        resourceId: _draft.asrProvider == SpeechProvider.volcengine,
        keyNote: _draft.asrProvider == SpeechProvider.volcengine
            ? t('识别和合成共用这一个密钥', 'Recognition and synthesis share this key')
            : null,
        model:
            _draft.asrProvider != SpeechProvider.selfHosted &&
            _draft.asrProvider != SpeechProvider.volcengine,
        optionalKey: _draft.asrProvider == SpeechProvider.selfHosted,
      ),
    ],
    ..._voicePackOffer(),
  ];

  List<String> _modelOptions() {
    final models = IntegratedVoiceCatalog.models(_draft.integratedProfile);
    final saved = _draft.integrated.model;
    return saved.isEmpty || models.contains(saved)
        ? models
        : [...models, saved];
  }

  List<String> _voiceOptions(String model) {
    final voices = IntegratedVoiceCatalog.voices(
      _draft.integratedProfile,
      model,
    );
    final saved = _draft.integrated.voice;
    return saved.isEmpty || voices.contains(saved)
        ? voices
        : [...voices, saved];
  }

  void _selectIntegratedProvider(IntegratedVoiceService? value) {
    if (value == null || value == _draft.integratedProfile) return;
    final model = IntegratedVoiceCatalog.defaultModel(value);
    setState(() {
      _draft = _draft.copyWith(
        integratedProfile: value,
        integrated: _draft.integrated.copyWith(
          endpoint: IntegratedVoiceCatalog.officialEndpoint(value),
          model: model,
          voice: IntegratedVoiceCatalog.defaultVoice(value, model),
          key: '',
        ),
      );
      _endpointRewritten = false;
    });
  }

  void _selectIntegratedModel(String? value) {
    if (value == null || value == _draft.integrated.model) return;
    setState(() {
      _draft = _draft.copyWith(
        integrated: _draft.integrated.copyWith(
          model: value,
          voice: IntegratedVoiceCatalog.defaultVoice(
            _draft.integratedProfile,
            value,
          ),
        ),
      );
    });
  }

  void _selectIntegratedVoice(String? value) {
    if (value == null || value == _draft.integrated.voice) return;
    setState(() {
      _draft = _draft.copyWith(
        integrated: _draft.integrated.copyWith(voice: value),
      );
    });
  }

  /// Service, voice and key for a realtime call; the model waits behind
  /// 「高级」. There is no address: the provider's official one is used.
  List<Widget> _integratedFields() {
    final provider = _draft.integratedProfile;
    final model = _draft.integrated.model;
    final savedVoice = _draft.integrated.voice;
    final voice = savedVoice.isEmpty
        ? IntegratedVoiceCatalog.defaultVoice(provider, model)
        : savedVoice;
    final voices = _voiceOptions(model);
    return [
      const SizedBox(height: 12),
      DropdownButtonFormField<IntegratedVoiceService>(
        borderRadius: BorderRadius.circular(NovaRadius.panel),
        dropdownColor: Nova.inset,
        key: const ValueKey('integrated.provider'),
        initialValue: provider,
        isExpanded: true,
        decoration: InputDecoration(labelText: t('服务', 'Service')),
        items: [
          for (final value in IntegratedVoiceService.values)
            DropdownMenuItem(
              value: value,
              child: Text(integratedServiceLabel(value)),
            ),
        ],
        onChanged: _saving ? null : _selectIntegratedProvider,
      ),
      const SizedBox(height: 12),
      // Reset the form-field state when the model (or provider) changes so the
      // voice dropdown displays the model's default voice.
      KeyedSubtree(
        key: ValueKey('integrated.voice.rebuild.${provider.name}.$model'),
        child: DropdownButtonFormField<String>(
          borderRadius: BorderRadius.circular(NovaRadius.panel),
          dropdownColor: Nova.inset,
          key: const ValueKey('integrated.voice'),
          initialValue: voice,
          isExpanded: true,
          decoration: InputDecoration(labelText: t('声音', 'Voice')),
          items: [
            for (final value in voices)
              DropdownMenuItem(value: value, child: Text(value)),
          ],
          onChanged: _saving ? null : _selectIntegratedVoice,
        ),
      ),
      if (_endpointRewritten) ...[
        const SizedBox(height: 12),
        Text(
          t(
            '已改用官方地址，旧地址的密钥不会沿用，请重新配置。',
            'Switched to the official address; keys for the old one are not reused. Set the key again.',
          ),
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
      const SizedBox(height: 12),
      _credentialControl(
        'integrated',
        _draft.integrated.endpoint,
        credentialId: _draft.integrated.credentialId,
        onConfigured: (id) => _draft = _draft.copyWith(
          integrated: _draft.integrated.copyWith(credentialId: id),
        ),
      ),
      _advanced('integrated', summary: model, [
        // Reset the form-field state when the provider changes so the
        // dropdown displays the new provider's defaults.
        KeyedSubtree(
          key: ValueKey('integrated.model.rebuild.${provider.name}'),
          child: DropdownButtonFormField<String>(
            borderRadius: BorderRadius.circular(NovaRadius.panel),
            dropdownColor: Nova.inset,
            key: const ValueKey('integrated.model'),
            initialValue: model,
            isExpanded: true,
            decoration: InputDecoration(labelText: t('模型', 'Model')),
            items: [
              for (final value in _modelOptions())
                DropdownMenuItem(value: value, child: Text(value)),
            ],
            onChanged: _saving ? null : _selectIntegratedModel,
          ),
        ),
      ]),
    ];
  }

  /// Thinking: the voice model that answers in a call.
  List<Widget> _forebrainFields({bool header = true}) => [
    if (header) _section(_thinkTitle),
    KeyedSubtree(
      key: ValueKey(_forebrainFilled),
      child: DropdownButtonFormField<String>(
        borderRadius: BorderRadius.circular(NovaRadius.panel),
        dropdownColor: Nova.inset,
        key: const ValueKey('fastLlm.provider'),
        initialValue: _forebrainPreset?.id ?? 'custom',
        isExpanded: true,
        decoration: InputDecoration(labelText: t('模型服务', 'Model provider')),
        items: [
          for (final preset in modelPresets)
            DropdownMenuItem(
              value: preset.id,
              child: Text(
                preset.label(widget.language),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          DropdownMenuItem(
            value: 'custom',
            child: Text(t('OpenAI 兼容', 'OpenAI-compatible')),
          ),
        ],
        onChanged: _saving
            ? null
            : (id) {
                if (id == null) return;
                setState(() {
                  _forebrainPreset = ModelPreset.byId(id);
                  _llm.credentialId = null;
                  final preset = _forebrainPreset;
                  if (preset == null) return;
                  _llm.replace(
                    VoiceServiceConfiguration(
                      endpoint: preset.endpoint,
                      model: preset.recommendedModels.firstOrNull ?? '',
                    ),
                  );
                  _draft = _draft.copyWith(
                    fastLlmProtocol: preset.protocol == ModelProtocol.responses
                        ? FastLlmProtocol.responses
                        : FastLlmProtocol.chatCompletions,
                  );
                });
              },
      ),
    ),
    const SizedBox(height: 12),
    if (_forebrainPreset == null) ...[
      DropdownButtonFormField<FastLlmProtocol>(
        borderRadius: BorderRadius.circular(NovaRadius.panel),
        dropdownColor: Nova.inset,
        key: const ValueKey('fastLlm.protocol'),
        initialValue: _draft.fastLlmProtocol,
        isExpanded: true,
        decoration: InputDecoration(labelText: t('API 协议', 'API protocol')),
        items: const [
          DropdownMenuItem(
            value: FastLlmProtocol.responses,
            child: Text('Responses'),
          ),
          DropdownMenuItem(
            value: FastLlmProtocol.chatCompletions,
            child: Text('Chat Completions'),
          ),
          DropdownMenuItem(
            value: FastLlmProtocol.arkResponses,
            child: Text('Ark Responses'),
          ),
        ],
        onChanged: _saving
            ? null
            : (value) {
                if (value != null && value != _draft.fastLlmProtocol) {
                  setState(() {
                    _draft = _draft.copyWith(fastLlmProtocol: value);
                    _llm.replace(const VoiceServiceConfiguration());
                  });
                }
              },
      ),
      const SizedBox(height: 12),
    ],
    _fields('fastLlm', _llm, custom: _forebrainPreset == null),
    if (_forebrainPreset == null &&
        _draft.fastLlmProtocol == FastLlmProtocol.arkResponses)
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          t(
            '填写完整的 Ark /responses 地址。长任务仍交给手机后脑。',
            'Use the full Ark /responses URL. Longer tasks stay with the phone brain.',
          ),
          style: NovaText.caption,
        ),
      ),
  ];

  /// Step by step: hear, think, speak, one card each. A card shows one line
  /// (who does it, and whether it needs a look) and opens in place; one that
  /// is missing its key opens by itself. Speaking is the reading voice, set
  /// on its own page so it is the same everywhere.
  List<Widget> _stepwiseFields() {
    final asrLocal = _draft.asrProvider == SpeechProvider.local;
    final asrModel = _asr.model.text.trim();
    final listenProblem =
        asrLocal || _draft.asrProvider == SpeechProvider.selfHosted
        ? false
        : _keyMissing(_asr.endpoint.text, _asr.credentialId);
    final thinkLocal = _draft.localFastLlm;
    final llmModel = _llm.model.text.trim();
    final thinkProblem = thinkLocal
        ? false
        : _keyMissing(_llm.endpoint.text, _llm.credentialId);
    return [
      _fold(
        'listen',
        icon: LucideIcons.mic,
        title: t('听 · 语音识别', 'Hear · speech recognition'),
        summary: [
          speechProviderLabel(
            _draft.asrProvider,
            asr: true,
            language: widget.language,
          ),
          if (!asrLocal && asrModel.isNotEmpty) asrModel,
        ].join(' · '),
        problem: listenProblem,
        body: [
          ..._asrFields(),
          if (_draft.asrProvider == SpeechProvider.selfHosted)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                t(
                  '自部署服务必须兼容 Nova 的 ASR WebSocket 协议，并可由手机直接访问。',
                  'Self-hosted services must speak Nova’s ASR WebSocket protocol and be reachable from this phone.',
                ),
                style: NovaText.caption,
              ),
            ),
        ],
      ),
      // A call left thinking on the phone (its reading voice moved to the
      // cloud on its own page, say) shows that choice until it is changed.
      _fold(
        'think',
        icon: LucideIcons.messageCircle,
        title: t('想 · 对话模型', 'Think · conversation model'),
        summary: thinkLocal
            ? t('这台手机', 'This phone')
            : [
                _forebrainPreset?.label(widget.language) ??
                    t('OpenAI 兼容', 'OpenAI-compatible'),
                if (llmModel.isNotEmpty) llmModel,
              ].join(' · '),
        problem: thinkProblem,
        body: thinkLocal
            ? _offlineThinkFields(header: false)
            : _forebrainFields(header: false),
      ),
      _foldLink(
        icon: LucideIcons.volume2,
        title: t('说 · 朗读的声音', 'Speak · the reading voice'),
        summary: speechProviderLabel(
          _draft.ttsProvider,
          language: widget.language,
        ),
        onTap: _saving ? null : _openReading,
      ),
    ];
  }

  /// The cards on the step-by-step page that the user opened or closed, or
  /// that opened by themselves; the rest stay closed. Once a card has opened
  /// for a missing key it stays open, so fixing the key does not snap it
  /// shut under the user's hand.
  final _folds = <String, bool>{};

  Widget _foldHead({
    required IconData icon,
    required String title,
    required String summary,
    bool? problem,
    required Widget trailing,
  }) => Padding(
    padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
    child: Row(
      children: [
        NovaIconTile(icon),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: NovaText.body.copyWith(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 2),
              Text(
                problem == true
                    ? '$summary · ${t('还没配密钥', 'no key yet')}'
                    : summary,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: NovaText.caption.copyWith(
                  color: problem == true ? Nova.amber : Nova.secondary,
                ),
              ),
            ],
          ),
        ),
        if (problem != null)
          Padding(
            padding: const EdgeInsets.only(left: 8),
            child: Icon(
              problem ? LucideIcons.circleAlert : LucideIcons.circleCheck,
              size: 18,
              color: problem ? Nova.amber : Nova.ok,
            ),
          ),
        trailing,
      ],
    ),
  );

  Widget _foldCard(Widget child) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Material(
      color: Nova.sheetCell,
      borderRadius: BorderRadius.circular(NovaRadius.panel),
      clipBehavior: Clip.antiAlias,
      child: child,
    ),
  );

  Widget _fold(
    String slot, {
    required IconData icon,
    required String title,
    required String summary,
    bool? problem,
    required List<Widget> body,
  }) {
    if (problem == true) _folds.putIfAbsent(slot, () => true);
    final open = _folds[slot] ?? false;
    final reduce = MediaQuery.disableAnimationsOf(context);
    return _foldCard(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: open,
            child: InkWell(
              key: ValueKey('call.fold.$slot'),
              onTap: () => setState(() => _folds[slot] = !open),
              child: _foldHead(
                icon: icon,
                title: title,
                summary: summary,
                problem: problem,
                trailing: Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: AnimatedRotation(
                    turns: open ? .5 : 0,
                    duration: reduce
                        ? Duration.zero
                        : const Duration(milliseconds: 200),
                    child: Icon(
                      LucideIcons.chevronDown,
                      size: 18,
                      color: Nova.tertiary,
                    ),
                  ),
                ),
              ),
            ),
          ),
          ClipRect(
            child: AnimatedSize(
              duration: reduce
                  ? Duration.zero
                  : const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: open
                  ? Padding(
                      key: ValueKey('call.fold.$slot.body'),
                      padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: body,
                      ),
                    )
                  : const SizedBox(width: double.infinity),
            ),
          ),
        ],
      ),
    );
  }

  /// A card with one setting that lives on its own page: it opens that page.
  Widget _foldLink({
    required IconData icon,
    required String title,
    required String summary,
    VoidCallback? onTap,
  }) => _foldCard(
    InkWell(
      key: const ValueKey('call.readingVoice'),
      onTap: onTap,
      child: _foldHead(
        icon: icon,
        title: title,
        summary: summary,
        trailing: Padding(
          padding: const EdgeInsets.only(left: 6),
          child: Icon(LucideIcons.chevronRight, size: 18, color: Nova.tertiary),
        ),
      ),
    ),
  );

  /// On-device: both halves on the phone, or the download that gets them.
  List<Widget> _offlineFields() => [
    _localNote(asr: true),
    _localNote(asr: false),
    ..._voicePackOffer(),
    ..._offlineThinkFields(),
  ];

  /// Thinking on 「本地离线」: this phone or a cloud model. The phone is
  /// offered only where it can run the model; until it is downloaded its row
  /// is the download.
  List<Widget> _offlineThinkFields({bool header = true}) {
    final manager = widget.localModels;
    if (!(_llmFits || _draft.localFastLlm)) {
      return _forebrainFields(header: header);
    }
    final local = _draft.localFastLlm;
    Widget check(bool on) => NovaCheck(
      on: on,
      icon: Icon(LucideIcons.check, size: 18, color: Nova.accent),
    );
    return [
      if (header) _section(_thinkTitle),
      NovaSection(
        surface: Nova.sheetCell,
        children: [
          if (_llmInstalled || local)
            Semantics(
              container: true,
              selected: local,
              inMutuallyExclusiveGroup: true,
              child: NovaTile(
                key: const ValueKey('call.think.phone'),
                surface: Nova.sheetCell,
                leading: NovaIconTile(LucideIcons.cpu),
                title: t('这台手机', 'This phone'),
                subtitle: Text(
                  manager == null
                      ? t('本地模型暂时用不了', 'The on-device model is unavailable')
                      : _llmInstalled
                      ? manager.model(_callLlm).name
                      : t('本地模型已删除，下载后才能用', 'Deleted. Download it to use it'),
                ),
                trailing: check(local),
                onTap: _saving || local ? null : () => setState(_thinkOnPhone),
              ),
            )
          else if (manager != null)
            LocalModelRow.chat(
              manager,
              id: _callLlm,
              language: widget.language,
            ),
          Semantics(
            container: true,
            selected: !local,
            inMutuallyExclusiveGroup: true,
            child: NovaTile(
              key: const ValueKey('call.think.cloud'),
              surface: Nova.sheetCell,
              leading: NovaIconTile(LucideIcons.cloud),
              title: t('云端模型', 'Cloud model'),
              subtitle: Text(t('通话里也能派活', 'Can also get things done in calls')),
              trailing: check(!local),
              onTap: _saving || !local ? null : () => setState(_thinkInCloud),
            ),
          ),
        ],
      ),
      if (local)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            t(
              '本地模型只陪你聊天，不能在通话里办事。',
              'On this phone it only chats; it cannot get things done in calls.',
            ),
            key: const ValueKey('call.think.phoneNote'),
            style: NovaText.caption,
          ),
        )
      else ...[
        const SizedBox(height: 12),
        ..._forebrainFields(header: false),
      ],
    ];
  }

  void _thinkOnPhone() {
    if (_draft.localFastLlm) return;
    _cloudForebrain = (_draft.fastLlmProtocol, _llm.value);
    _llm.replace(VoiceConfiguration.localFastLlmService);
    _forebrainPreset = null;
    _draft = _draft.copyWith(fastLlmProtocol: FastLlmProtocol.local);
    if (_error == _missingLlmMessage) _error = null;
  }

  /// Fills an empty cloud thinking model with one the user already has a
  /// key for; never over anything typed or picked meanwhile, and not as an
  /// unsaved edit.
  Future<void> _suggestForebrain() async {
    final asked = jsonEncode(_edited.toJson());
    final suggested = await widget.settings.suggestedFastLlm();
    if (suggested == null || !mounted) return;
    _suggestedForebrain = suggested;
    if (_draft.localFastLlm || _llm.endpoint.text.trim().isNotEmpty) return;
    // Anything typed or picked while it was looking wins over the guess.
    if (jsonEncode(_edited.toJson()) != asked) return;
    final untouched =
        jsonEncode(_edited.toJson()) == jsonEncode(_opened.toJson());
    setState(() {
      final (protocol, service) = suggested;
      _llm.replace(service);
      _forebrainPreset = ModelPreset.forEndpoint(service.endpoint);
      _forebrainFilled++;
      _draft = _draft.copyWith(fastLlmProtocol: protocol);
      if (_error == _missingLlmMessage) _error = null;
    });
    if (untouched) _opened = _edited;
  }

  void _thinkInCloud() {
    if (!_draft.localFastLlm) return;
    final (protocol, service) =
        _cloudForebrain ??
        _suggestedForebrain ??
        (
          const VoiceConfiguration().fastLlmProtocol,
          const VoiceConfiguration().fastLlm,
        );
    _llm.replace(service);
    _forebrainPreset = ModelPreset.forEndpoint(service.endpoint);
    _draft = _draft.copyWith(fastLlmProtocol: protocol);
    if (_error == _missingLlmMessage) _error = null;
  }

  /// The model finished downloading while this page is open: on 「本地离线」
  /// with no cloud voice model that works, it is picked at once.
  /// Never after the user undid an automatic switch; never over a choice
  /// made while it was checking.
  Future<void> _adoptLocalForebrain() async {
    if (callModeOf(_draft) != CallMode.offline || _draft.localFastLlm) return;
    final asked = jsonEncode(_edited.toJson());
    var works = true;
    try {
      works =
          await OfflineVoiceAutoEnable.declined() ||
          await widget.settings.cloudFastLlmWorks(_edited);
    } catch (_) {}
    if (!mounted ||
        works ||
        _saving ||
        !_llmInstalled ||
        jsonEncode(_edited.toJson()) != asked) {
      return;
    }
    setState(_thinkOnPhone);
  }

  /// Opens the reading page; what it saved replaces this page's copy of the
  /// reading voice, so saving here never undoes it.
  Future<void> _openReading() async {
    final saved = await showVoiceSettings(
      context,
      widget.settings,
      speechOnly: true,
      language: widget.language,
      speech: widget.speech,
    );
    if (saved != true || !mounted) return;
    // A key set there (one shared with recognition, say) counts here too.
    _keyLookups.clear();
    _keysKnown.clear();
    VoiceConfiguration? latest;
    try {
      latest = await widget.settings.readDraft();
    } catch (_) {
      return;
    }
    if (latest == null || !mounted) return;
    final reading = latest;
    setState(() {
      _tts.replace(reading.tts);
      _draft = _draft.copyWith(ttsProvider: reading.ttsProvider);
      if (reading.ttsProvider != SpeechProvider.local) {
        _cloudTts = reading.ttsProvider;
      }
      _opened = _opened.copyWith(
        ttsProvider: reading.ttsProvider,
        tts: _tts.value,
      );
    });
  }

  Widget _sourceTile({required bool local}) {
    final selected = (_draft.ttsProvider == SpeechProvider.local) == local;
    return ListTile(
      key: ValueKey(local ? 'tts.source.local' : 'tts.source.cloud'),
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        local ? LucideIcons.smartphone : LucideIcons.cloud,
        color: selected ? Nova.accent : Nova.secondary,
      ),
      title: Text(local ? t('本地离线', 'On-device') : t('云端声音', 'Cloud voice')),
      subtitle: Text(
        local
            ? _ttsInstalled
                  ? t('不联网，不花钱', 'Offline and free')
                  : t('先下载离线语音', 'Download the offline voice first')
            : t('Gemini、火山、StepFun…', 'Gemini, Volcengine, StepFun…'),
      ),
      trailing: NovaCheck(
        on: selected,
        size: 20,
        icon: Icon(LucideIcons.check, color: Nova.accent, size: 20),
      ),
      selected: selected,
      onTap: _saving || selected
          ? null
          : () => setState(
              () => _switchProvider(
                local ? SpeechProvider.local : _cloudTts,
                asr: false,
              ),
            ),
    );
  }

  /// The reading page: whether replies are read, and in which voice.
  List<Widget> _readingFields() {
    final local = _draft.ttsProvider == SpeechProvider.local;
    final name = speechProviderLabel(
      _draft.ttsProvider,
      language: widget.language,
    );
    return [
      _autoReadSwitch(),
      _section(t('声音', 'Voice')),
      // A saved on-device voice always keeps the way back to the cloud.
      if (_offersOffline || local) ...[
        _sourceTile(local: true),
        _sourceTile(local: false),
        const SizedBox(height: 8),
      ],
      if (local) ...[
        _localNote(asr: false),
        if (_speech != null && !_localMissing(asr: false)) ...[
          const SizedBox(height: 8),
          Align(alignment: Alignment.centerLeft, child: _previewButton()),
          if (_previewError != null) _previewNotice(),
        ],
        ..._voicePackOffer(),
      ] else ...[
        _speechSelector(asr: false, includeLocal: false),
        const SizedBox(height: 12),
        _fields(
          'TTS',
          _tts,
          custom: _customService(_draft.ttsProvider),
          websocket: _draft.ttsProvider == SpeechProvider.volcengine,
          resourceId: _draft.ttsProvider == SpeechProvider.volcengine,
          voicePresets: switch (_draft.ttsProvider) {
            SpeechProvider.volcengine => VoiceConfiguration.volcengineVoices,
            SpeechProvider.elevenLabs => ElevenLabsCatalog.voices,
            _ => const [],
          },
          keyNote: _draft.ttsProvider == SpeechProvider.volcengine
              ? t('识别和合成共用这一个密钥', 'Recognition and synthesis share this key')
              : null,
          model:
              _draft.ttsProvider != SpeechProvider.selfHosted &&
              _draft.ttsProvider != SpeechProvider.volcengine,
          voice: _draft.ttsProvider != SpeechProvider.selfHosted,
          optionalKey: _draft.ttsProvider == SpeechProvider.selfHosted,
          fallback: _ttsInstalled
              ? t(
                  '$name 还不能用，先用本地离线声音念。',
                  '$name can’t be used yet; the on-device voice reads meanwhile.',
                )
              : null,
        ),
      ],
      Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Text(
          t(
            '语音消息和分步通话也用这个声音。',
            'Voice messages and step-by-step calls use this voice too.',
          ),
          style: NovaText.caption,
        ),
      ),
    ];
  }

  /// Applies at once, apart from the form: it decides when speech is used,
  /// not how. It does not turn on while no voice could speak; it says so.
  Widget _autoReadSwitch() => ValueListenableBuilder<bool>(
    valueListenable: AutoRead.enabled,
    builder: (context, on, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile.adaptive(
          key: const ValueKey('TTS.autoRead'),
          contentPadding: EdgeInsets.zero,
          title: Text(t('自动朗读回复', 'Read replies aloud')),
          subtitle: Text(
            t(
              '回完就念；发新消息或停止生成时停下。',
              'Each reply is read once written; it stops when you send or stop.',
            ),
          ),
          value: on,
          onChanged: (value) => unawaited(_setAutoRead(value)),
        ),
        if (_autoReadNeedsVoice && !on)
          Text(
            t('先选一个能用的声音，再打开。', 'Pick a voice that works, then turn this on.'),
            key: const ValueKey('TTS.autoRead.needsVoice'),
            style: NovaText.caption.copyWith(color: Nova.red),
          ),
      ],
    ),
  );

  Future<void> _setAutoRead(bool value) async {
    if (!value) {
      setState(() => _autoReadNeedsVoice = false);
      await AutoRead.set(false);
      return;
    }
    var usable = true;
    try {
      usable = await widget.settings.readForSpeech() != null;
    } catch (_) {
      usable = false;
    }
    // On the reading page the voice being set up counts too: saving it
    // follows, so the switch need not wait for a save and a reopen.
    if (!usable && widget.speechOnly) {
      if (_draft.ttsProvider == SpeechProvider.local) {
        usable = !_localMissing(asr: false);
      } else {
        try {
          usable = voiceTtsAvailable(
            await widget.settings.resolveSpeechDraft(_edited),
          );
        } catch (_) {}
      }
    }
    if (!mounted) return;
    setState(() => _autoReadNeedsVoice = !usable);
    if (usable) {
      // Switching reading on means hearing it: a mute left on from the chat's
      // speaker key is lifted too.
      await AutoRead.set(true);
      await AutoRead.setMuted(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final mode = callModeOf(_draft);
    return UnsavedGuard(
      dirty: () => jsonEncode(_edited.toJson()) != jsonEncode(_opened.toJson()),
      // A save in flight finishes before the page can be closed.
      blocked: () => _saving,
      discarded: false,
      language: widget.language,
      child: Scaffold(
        backgroundColor: Nova.sheet,
        appBar: AppBar(
          backgroundColor: Nova.sheet,
          centerTitle: true,
          // Room for 「Cancel」 at large text sizes; the bar text stops growing
          // at 1.3x so it never wraps or clips.
          leadingWidth: 96,
          leading: TextButton(
            key: const ValueKey('voice.cancel'),
            onPressed: _saving ? null : () => Navigator.of(context).pop(false),
            child: MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.3,
              child: Text(t('取消', 'Cancel'), maxLines: 1, softWrap: false),
            ),
          ),
          title: Text(
            widget.dictationOnly
                ? t('语音输入设置', 'Voice input settings')
                : widget.speechOnly
                ? t('朗读', 'Read aloud')
                : t('通话', 'Calls'),
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
          ),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 20),
              child: FilledButton(
                key: const ValueKey('voice.save'),
                onPressed: _saving ? null : _save,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(64, 36),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                ),
                child: MediaQuery.withClampedTextScaling(
                  maxScaleFactor: 1.3,
                  child: Text(_saving ? t('保存中…', 'Saving…') : t('保存', 'Save')),
                ),
              ),
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.dictationOnly) ...[
                  Text(
                    t(
                      '录音会发给你选的识别服务，转出的文字只填进输入框，改完再发。',
                      'Audio goes to the recognition service you choose; the text only fills the draft for you to edit and send.',
                    ),
                    style: NovaText.caption,
                  ),
                  const SizedBox(height: 12),
                  ..._asrFields(),
                ] else if (widget.speechOnly) ...[
                  ..._readingFields(),
                ] else ...[
                  if (!kIsWeb &&
                      defaultTargetPlatform == TargetPlatform.android)
                    SwitchListTile.adaptive(
                      key: const ValueKey('voice.recordingCompatible'),
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        t('兼容系统录屏', 'Screen recording compatibility'),
                      ),
                      subtitle: Text(
                        t(
                          '下次通话使用外放。请在系统录屏中选择设备声音和麦克风；部分手机仍无法同时录入。',
                          'Uses speakerphone on your next call. Select device audio and microphone in the system recorder; some phones cannot capture both.',
                        ),
                      ),
                      value: _draft.recordingCompatible,
                      onChanged: _saving
                          ? null
                          : (value) => setState(
                              () => _draft = _draft.copyWith(
                                recordingCompatible: value,
                              ),
                            ),
                    ),
                  _modeTabs(),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
                    child: Text(
                      _modeCaption(
                        mode == CallMode.offline ? CallMode.stepwise : mode,
                      ),
                      key: const ValueKey('call.modeCaption'),
                      style: NovaText.caption,
                    ),
                  ),
                  if (mode != CallMode.realtime &&
                      (_offersOffline || mode == CallMode.offline)) ...[
                    const SizedBox(height: 14),
                    _offlineCard(),
                  ],
                  ...switch (mode) {
                    CallMode.realtime => _integratedFields(),
                    CallMode.stepwise => _stepwiseFields(),
                    CallMode.offline => _offlineFields(),
                  },
                ],
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
