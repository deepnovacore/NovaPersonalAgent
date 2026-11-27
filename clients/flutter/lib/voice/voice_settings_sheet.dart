import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../agent_core/model_client.dart';
import '../agent_core/model_presets.dart';
import '../local_models/local_model_catalog.dart';
import '../local_models/local_model_manager.dart';
import '../local_models/local_runtime.dart';
import '../ui/components.dart' show NovaSection;
import '../ui/local_dialog.dart';
import '../ui/local_model_row.dart';
import '../ui/provider_credentials_sheet.dart';
import 'voice_settings.dart';
import '../ui/theme.dart';
import 'speech_player.dart';
import 'auto_read.dart';

Future<bool?> showVoiceSettings(
  BuildContext context,
  VoiceSettings settings, {
  bool dictationOnly = false,
  bool speechOnly = false,
  String language = 'zh',
  SpeechPlayer? speech,
}) async {
  final existing = await settings.readDraft();
  // Null off iOS, where no on-device voice is offered.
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
  final route = MaterialPageRoute<bool>(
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
  late VoiceConfiguration _draft;
  late final _ServiceFields _asr, _tts, _llm;
  final _byProvider = <(bool, SpeechProvider), VoiceServiceConfiguration>{};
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
  StreamSubscription<LocalModelEvent>? _localEvents;

  bool _installed(String id) {
    try {
      return widget.localModels?.installed(id) ?? false;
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
          model.runsOnIos &&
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
  // As shown: the integrated pipeline offers speech only with a player.
  bool get _savesTts =>
      !widget.dictationOnly &&
      (widget.speechOnly ||
          _draft.pipeline == VoicePipeline.cascaded ||
          _speech != null);

  String get _missingSaveMessage => t(
    '离线语音已删除。下载完成后才能保存，或换一个语音服务。',
    'Offline voice was deleted. Download it before saving, or choose another service.',
  );

  /// On-device recognition or synthesis has no address, key or voice to set.
  Widget _localNote({required bool asr}) => _localMissing(asr: asr)
      ? Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(
            t(
              '离线语音已删除，下载后才能用。',
              'Offline voice was deleted. Download it to use it.',
            ),
            key: ValueKey(asr ? 'ASR.localMissing' : 'TTS.localMissing'),
            style: NovaText.caption.copyWith(color: Nova.red),
          ),
        )
      : Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(
            asr
                ? t(
                    '在这台手机上识别，录音不会离开手机。',
                    'Recognized on this phone; audio never leaves it.',
                  )
                : t(
                    '在这台手机上朗读，文字不会离开手机。',
                    'Read aloud on this phone; text never leaves it.',
                  ),
            key: ValueKey(asr ? 'ASR.local' : 'TTS.local'),
            style: NovaText.caption,
          ),
        );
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
        _ => t(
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
        icon: _previewPhase == SpeechPhase.loading
            ? const RepaintBoundary(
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
                size: 16,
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
    final initial = widget.initial ?? const VoiceConfiguration();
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
    _opened = jsonEncode(_edited.toJson());
    // A pack finishing its download here becomes selectable right away.
    _localEvents = widget.localModels?.events.listen((event) {
      if (event is! LocalModelStateEvent || !mounted) return;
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

  late final String _opened;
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
        (_savesTts && _localMissing(asr: false))) {
      setState(() => _error = _missingSaveMessage);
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
        await widget.settings.save(_edited);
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

  void _selectPipeline(VoicePipeline value) {
    if (_draft.pipeline == value) return;
    setState(() => _draft = _draft.copyWith(pipeline: value));
  }

  Widget _pipelineTab(VoicePipeline value, String label) {
    final selected = _draft.pipeline == value;
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        inMutuallyExclusiveGroup: true,
        child: GestureDetector(
          key: ValueKey('pipeline.tab.${value.name}'),
          behavior: HitTestBehavior.opaque,
          onTap: _saving ? null : () => _selectPipeline(value),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            constraints: const BoxConstraints(minHeight: 40),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            // The chosen pipeline is a raised thumb on the inset track: lighter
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

  /// Two-tab pipeline selector. The selected tab is the pipeline and only that
  /// pipeline's fields are shown below it.
  Widget _pipelineTabs() {
    return Container(
      key: const ValueKey('pipeline.tabs'),
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: Nova.inset,
        borderRadius: BorderRadius.circular(NovaRadius.panel - 1),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          _pipelineTab(VoicePipeline.integrated, t('端到端', 'End-to-end')),
          const SizedBox(width: 4),
          _pipelineTab(VoicePipeline.cascaded, t('级联', 'Cascaded')),
        ],
      ),
    );
  }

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
    required ValueChanged<String> onConfigured,
  }) => FutureBuilder(
    future: endpoint.trim().isEmpty
        ? Future.value(null)
        : widget.settings.credentials.resolve(
            endpoint,
            credentialId: credentialId,
          ),
    builder: (context, snapshot) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          liveRegion: true,
          child: Row(
            children: [
              Icon(
                snapshot.hasData ? LucideIcons.circleCheck : LucideIcons.info,
                size: 16,
                color: snapshot.hasData
                    ? Nova.ok
                    : Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  snapshot.connectionState != ConnectionState.done
                      ? t('正在读取配置…', 'Checking saved credentials…')
                      : snapshot.hasError
                      ? t('配置读取失败，请重试', 'Could not read credentials')
                      : snapshot.hasData
                      ? t('密钥已配置', 'Key configured')
                      : optional
                      ? t(
                          '未配置密钥（服务允许时可不填）',
                          'No key saved (optional if supported)',
                        )
                      : t('密钥未配置', 'Key not configured'),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: snapshot.hasData
                        ? Nova.ok
                        : Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (note != null)
          Padding(
            padding: const EdgeInsets.only(top: 4, left: 22),
            child: Text(note, style: Theme.of(context).textTheme.bodySmall),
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
                      onChanged:
                          widget.settings.modelSettings.refreshApiKeyProjection,
                    );
                    if (mounted && id != null) {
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
          child: Text(t('配置密钥', 'Configure keys')),
        ),
      ],
    ),
  );

  Widget _fields(
    String title,
    _ServiceFields fields, {
    String? label,
    bool heading = true,
    bool endpoint = true,
    bool websocket = false,
    bool model = true,
    bool voice = false,
    bool optionalKey = false,
    bool optionalVoice = false,
    bool geminiBase = false,
    bool resourceId = false,
    bool advanced = false,
    List<(String, String, String)> voicePresets = const [],
    String? keyNote,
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
                  ? t('WSS 服务地址', 'WSS endpoint')
                  : t('HTTPS 服务地址', 'HTTPS endpoint'),
              helperText: geminiBase
                  ? t(
                      'Gemini API 基础地址，例如 https://generativelanguage.googleapis.com/v1beta',
                      'Gemini API base URL, e.g. https://generativelanguage.googleapis.com/v1beta',
                    )
                  : null,
            ),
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
              helperText: advanced
                  ? t(
                      '留空时沿用已保存的值，没有则用默认值',
                      'Leave blank to keep the saved value, or use the default',
                    )
                  : t(
                      '留空仅保留已保存的资源 ID',
                      'Leave blank to keep the saved resource ID',
                    ),
            ),
          );
    final items = <Widget>[
      if (endpointField != null && !advanced) endpointField,
      if (model)
        TextField(
          controller: fields.model,
          enabled: !_saving,
          key: ValueKey('$title.model'),
          autocorrect: false,
          decoration: InputDecoration(labelText: t('模型 ID', 'Model ID')),
        ),
      if (resourceField != null && !advanced) resourceField,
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
        onConfigured: (id) => fields.credentialId = id,
      ),
      if (advanced && (endpointField != null || resourceField != null))
        Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            key: ValueKey('$title.advanced'),
            tilePadding: EdgeInsets.zero,
            childrenPadding: const EdgeInsets.only(bottom: 4),
            title: Text(
              t('高级：服务地址与 Resource ID', 'Advanced: address and Resource ID'),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            subtitle: Text(
              t('一般不用改，已填好官方默认值', 'Official defaults are already filled in'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            children: [
              ?endpointField,
              if (endpointField != null && resourceField != null)
                const SizedBox(height: 12),
              ?resourceField,
            ],
          ),
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (heading)
          Padding(
            padding: const EdgeInsets.only(top: 16, bottom: 12),
            child: Text(
              label ?? title,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
        for (var index = 0; index < items.length; index++) ...[
          if (index > 0) const SizedBox(height: 12),
          items[index],
        ],
      ],
    );
  }

  Widget _speechSelector({required bool asr}) {
    final selected = asr ? _draft.asrProvider : _draft.ttsProvider;
    return DropdownButtonFormField<SpeechProvider>(
      borderRadius: BorderRadius.circular(NovaRadius.panel),
      dropdownColor: Nova.inset,
      key: ValueKey(asr ? 'asr.provider' : 'tts.provider'),
      initialValue: selected,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: asr
            ? t('语音识别服务', 'Speech recognition service')
            : t('语音合成服务', 'Speech synthesis service'),
      ),
      items: [
        const DropdownMenuItem(
          value: SpeechProvider.stepfun,
          child: Text('StepFun'),
        ),
        DropdownMenuItem(
          value: SpeechProvider.together,
          child: Text(asr ? 'Together AI' : 'Together AI / Orpheus'),
        ),
        if (!asr)
          const DropdownMenuItem(
            value: SpeechProvider.togetherKokoro,
            child: Text('Together AI / Kokoro'),
          ),
        if (asr)
          const DropdownMenuItem(
            value: SpeechProvider.mistral,
            child: Text('Mistral'),
          ),
        if (asr)
          const DropdownMenuItem(
            value: SpeechProvider.groq,
            child: Text('Groq'),
          ),
        const DropdownMenuItem(
          value: SpeechProvider.openRouter,
          child: Text('OpenRouter'),
        ),
        DropdownMenuItem(
          value: SpeechProvider.zhipu,
          child: Text(asr ? 'Zhipu / GLM-ASR (≤30s)' : 'Zhipu / GLM-TTS'),
        ),
        const DropdownMenuItem(
          value: SpeechProvider.openaiCompatible,
          child: Text('OpenAI / Compatible'),
        ),
        const DropdownMenuItem(
          value: SpeechProvider.siliconFlow,
          child: Text('SiliconFlow'),
        ),
        DropdownMenuItem(value: SpeechProvider.gemini, child: Text('Gemini')),
        DropdownMenuItem(
          value: SpeechProvider.volcengine,
          child: Text(t('火山语音', 'Volcengine')),
        ),
        DropdownMenuItem(
          value: SpeechProvider.selfHosted,
          child: Text(t('自部署服务', 'Self-hosted')),
        ),
        // Offered once installed; a saved choice stays listed either way.
        if ((asr ? _asrInstalled : _ttsInstalled) ||
            selected == SpeechProvider.local)
          DropdownMenuItem(
            value: SpeechProvider.local,
            child: Text(t('本机离线语音', 'On-device')),
          ),
      ],
      onChanged: _saving
          ? null
          : (value) {
              if (value == null || value == selected) return;
              setState(() {
                final fields = asr ? _asr : _tts;
                // Switching away and back within one edit restores what that
                // provider had, so stock defaults never replace custom values.
                _byProvider[(asr, selected)] = fields.value;
                final earlier = _byProvider[(asr, value)];
                fields.replace(
                  earlier ?? VoiceConfiguration.speechDefaults(value, asr: asr),
                );
                if (earlier != null) {
                  fields.resourceId.text = earlier.resourceId;
                }
                _draft = asr
                    ? _draft.copyWith(asrProvider: value)
                    : _draft.copyWith(ttsProvider: value);
              });
            },
    );
  }

  List<Widget> _asrFields() => [
    _speechSelector(asr: true),
    if (_draft.asrProvider == SpeechProvider.local)
      _localNote(asr: true)
    else ...[
      const SizedBox(height: 12),
      _fields(
        'ASR',
        _asr,
        heading: false,
        websocket:
            _draft.asrProvider == SpeechProvider.selfHosted ||
            _draft.asrProvider == SpeechProvider.volcengine,
        resourceId: _draft.asrProvider == SpeechProvider.volcengine,
        advanced: _draft.asrProvider == SpeechProvider.volcengine,
        keyNote: _draft.asrProvider == SpeechProvider.volcengine
            ? t('识别和合成共用这一个密钥', 'Recognition and synthesis share this key')
            : null,
        model:
            _draft.asrProvider != SpeechProvider.selfHosted &&
            _draft.asrProvider != SpeechProvider.volcengine,
        optionalKey: _draft.asrProvider == SpeechProvider.selfHosted,
        geminiBase: _draft.asrProvider == SpeechProvider.gemini,
      ),
    ],
    ..._voicePackOffer(),
  ];

  String _providerLabel(IntegratedVoiceService provider) => switch (provider) {
    IntegratedVoiceService.qwen => 'Qwen',
    IntegratedVoiceService.stepfun => 'StepFun',
    IntegratedVoiceService.openai => 'OpenAI',
    IntegratedVoiceService.gemini => 'Gemini Live',
  };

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

  /// Provider, model, voice and key for the built-in realtime service. There is
  /// no endpoint field: the app always uses the provider's official endpoint.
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
        decoration: InputDecoration(labelText: t('实时服务', 'Realtime service')),
        items: [
          for (final value in IntegratedVoiceService.values)
            DropdownMenuItem(value: value, child: Text(_providerLabel(value))),
        ],
        onChanged: _saving ? null : _selectIntegratedProvider,
      ),
      const SizedBox(height: 12),
      // Reset the form-field state when the provider changes so the dropdown
      // displays the new provider's defaults.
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
          decoration: InputDecoration(labelText: t('音色', 'Voice')),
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
            '服务地址已切换为官方地址。旧地址保存的密钥不会沿用，请到「配置密钥」配置该服务。',
            'The service address was switched to the official endpoint. Keys saved for the old address are not reused; configure credentials in Model provider.',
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
      if (_speech != null) ...[
        Padding(
          padding: const EdgeInsets.only(top: 20, bottom: 12),
          child: Text(
            t(
              '语音消息（可选）：Nova 的语音消息用下面的语音合成服务播放。',
              'Voice messages (optional): Nova\'s voice messages are played with this speech service.',
            ),
            key: const ValueKey('integrated.speechNote'),
            style: NovaText.caption,
          ),
        ),
        ..._ttsFields(),
      ],
    ];
  }

  List<Widget> _forebrainFields() => [
    Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 12),
      child: Text(
        t('前脑', 'Forebrain'),
        style: Theme.of(context).textTheme.titleSmall,
      ),
    ),
    DropdownButtonFormField<String>(
      borderRadius: BorderRadius.circular(NovaRadius.panel),
      dropdownColor: Nova.inset,
      key: const ValueKey('fastLlm.provider'),
      initialValue: _forebrainPreset?.id ?? 'custom',
      isExpanded: true,
      decoration: InputDecoration(labelText: t('模型厂商', 'Provider')),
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
          child: Text(t('自定义（OpenAI 兼容）', 'Custom (OpenAI-compatible)')),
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
    const SizedBox(height: 12),
    if (_forebrainPreset == null)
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
    _fields(
      'fastLlm',
      _llm,
      heading: false,
      endpoint: _forebrainPreset == null,
    ),
    Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Text(
        _forebrainPreset != null
            ? t(
                '前脑负责语音对话，长任务仍交给手机后脑。',
                'The forebrain handles voice chat; longer tasks stay with the phone brain.',
              )
            : _draft.fastLlmProtocol == FastLlmProtocol.arkResponses
            ? t(
                '填写完整的 Ark /responses 地址。此模型负责语音对话，长任务仍交给手机后脑。',
                'Use the full Ark /responses URL. This model handles voice chat; longer tasks stay with the phone brain.',
              )
            : t(
                '填写 Base URL 或完整接口地址，协议由上方选项决定。此模型负责语音对话，长任务仍交给手机后脑。',
                'Use a base URL or full endpoint; the protocol is set above. This model handles voice chat; longer tasks stay with the phone brain.',
              ),
      ),
    ),
  ];

  List<Widget> _cascadedFields() => [
    const SizedBox(height: 12),
    ..._asrFields(),
    ..._forebrainFields(),
    const SizedBox(height: 12),
    ..._ttsFields(),
    if (_draft.asrProvider == SpeechProvider.selfHosted ||
        _draft.ttsProvider == SpeechProvider.selfHosted)
      Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Text(
          t(
            '自部署服务必须兼容 Nova 的 ASR WebSocket / TTS HTTP PCM 协议，并可由手机直接访问。',
            'Self-hosted services must speak Nova’s ASR WebSocket / TTS HTTP PCM protocols and be reachable from this phone.',
          ),
        ),
      ),
  ];

  List<Widget> _ttsFields() => [
    _speechSelector(asr: false),
    if (_draft.ttsProvider == SpeechProvider.local)
      _localNote(asr: false)
    else
      _fields(
        'TTS',
        _tts,
        websocket: _draft.ttsProvider == SpeechProvider.volcengine,
        resourceId: _draft.ttsProvider == SpeechProvider.volcengine,
        advanced: _draft.ttsProvider == SpeechProvider.volcengine,
        voicePresets: _draft.ttsProvider == SpeechProvider.volcengine
            ? VoiceConfiguration.volcengineVoices
            : const [],
        keyNote: _draft.ttsProvider == SpeechProvider.volcengine
            ? t('识别和合成共用这一个密钥', 'Recognition and synthesis share this key')
            : null,
        model:
            _draft.ttsProvider != SpeechProvider.selfHosted &&
            _draft.ttsProvider != SpeechProvider.volcengine,
        voice: _draft.ttsProvider != SpeechProvider.selfHosted,
        optionalKey: _draft.ttsProvider == SpeechProvider.selfHosted,
        geminiBase: _draft.ttsProvider == SpeechProvider.gemini,
      ),
    // Recognition fields offer the pack already when they are on screen.
    if (widget.speechOnly || _draft.pipeline == VoicePipeline.integrated)
      ..._voicePackOffer(),
    _autoReadSwitch(),
  ];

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
              '聊天里 Nova 回复写完就用上面的声音念出来；发新消息或停止生成时停下。',
              'Nova reads each chat reply in the voice above once it is written, and stops when you send or stop.',
            ),
          ),
          value: on,
          onChanged: (value) => unawaited(_setAutoRead(value)),
        ),
        if (_autoReadNeedsVoice && !on)
          Text(
            t('先选一个朗读声音', 'Pick a read-aloud voice first'),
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
    if (!mounted) return;
    setState(() => _autoReadNeedsVoice = !usable);
    if (usable) await AutoRead.set(true);
  }

  @override
  Widget build(BuildContext context) => UnsavedGuard(
    dirty: () => jsonEncode(_edited.toJson()) != _opened,
    // A save in flight finishes before the page can be closed.
    blocked: () => _saving,
    discarded: false,
    language: widget.language,
    child: Scaffold(
      backgroundColor: Nova.sheet,
      appBar: AppBar(
        backgroundColor: Nova.sheet,
        centerTitle: true,
        // Room for 「Cancel」 at large text sizes; the bar text stops growing at
        // 1.3x so it never wraps or clips.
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
              ? t('语音播放', 'Voice playback')
              : t('手机独立语音', 'Standalone voice'),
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
                    '录音会发送给你选择的语音识别服务。转写结果仅填入输入框，你可以修改后再发送。密钥保存在本机安全存储中。',
                    'Audio is sent to your selected speech recognition service. The transcript only fills the message draft; you can edit it before sending. Credentials stay in this device’s secure storage.',
                  ),
                  style: NovaText.caption,
                ),
                const SizedBox(height: 12),
                ..._asrFields(),
                if (_draft.asrProvider == SpeechProvider.selfHosted)
                  Text(
                    t(
                      '自部署的识别服务需兼容 Nova，并能被手机直接访问。',
                      'Your self-hosted recognition service must be compatible with Nova and reachable from this phone.',
                    ),
                  ),
              ] else if (widget.speechOnly) ...[
                Text(
                  t(
                    '语音消息在这部手机上合成播放：文字会发送给你选择的语音合成服务，可能产生费用。密钥保存在本机安全存储中。',
                    'Voice messages are synthesized on this phone: their text is sent to your selected speech service, which may incur charges. Credentials stay in this device’s secure storage.',
                  ),
                  style: NovaText.caption,
                ),
                const SizedBox(height: 12),
                ..._ttsFields(),
              ] else ...[
                Text(
                  t(
                    '手机直连所选服务，密钥统一在「配置密钥」中管理。',
                    'Connects directly to the selected service. Manage credentials in Model provider.',
                  ),
                  style: NovaText.caption,
                ),
                const SizedBox(height: 16),
                if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
                  SwitchListTile.adaptive(
                    key: const ValueKey('voice.recordingCompatible'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(t('兼容系统录屏', 'Screen recording compatibility')),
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
                _pipelineTabs(),
                if (_draft.pipeline == VoicePipeline.integrated)
                  ..._integratedFields()
                else
                  ..._cascadedFields(),
              ],
              const SizedBox(height: 16),
              Text(
                t(
                  '请使用你有权访问的服务、模型和凭据。服务可用性与费用以供应商账户为准。',
                  'Use services, models and credentials you are authorized to access. Availability and charges depend on your provider account.',
                ),
                style: NovaText.caption,
              ),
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
