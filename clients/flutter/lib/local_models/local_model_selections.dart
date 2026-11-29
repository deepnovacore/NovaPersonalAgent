import '../agent_core/model_client.dart';
import '../agent_core/model_settings.dart';
import '../space/space_storage.dart';
import '../voice/voice_settings.dart';
import 'local_runtime.dart';

/// A saved choice that runs on an on-device model.
enum LocalModelUse {
  conversation,
  dictation,
  readAloud,

  /// Calls think with it ([FastLlmProtocol.local]).
  calls,
}

/// What deleting a set of models would take away, said before it happens.
class LocalModelUsage {
  const LocalModelUsage(this.uses, {this.cloudVoiceReady = false});
  final Set<LocalModelUse> uses;

  /// Whether the stock cloud voice a released voice stage falls back to has a
  /// key saved, so it works right away.
  final bool cloudVoiceReady;
}

/// The saved choices that point at on-device models, in every Space, so
/// deleting a model can say what it changes and undo those choices before any
/// file goes: the model files are shared by the whole phone.
abstract interface class LocalModelSelections {
  Future<LocalModelUsage> usage(List<String> ids);

  /// Clears every saved choice that runs one of [ids] and frees the engines,
  /// so nothing is left configured to use files about to be deleted.
  Future<void> release(List<String> ids);
}

/// [LocalModelSelections] over the conversation and voice settings.
class SettingsLocalModelSelections implements LocalModelSelections {
  SettingsLocalModelSelections({
    required this.model,
    required this.voice,
    this._runtime,
  });

  /// The open Space's settings.
  final ModelSettings model;
  final VoiceSettings voice;
  final LocalRuntime? _runtime;
  LocalRuntime get runtime => _runtime ?? LocalRuntime.instance;

  /// The open Space's settings, then every saved Space's. The latter are
  /// headless: the native task settings belong to the open Space only.
  Future<List<(ModelSettings, VoiceSettings)>> _everySpace() async => [
    (model, voice),
    for (final space in await SpaceCatalog.saved())
      SpaceStorage.runScoped(
        space,
        () => (
          ModelSettings(storage: model.storage, headless: true),
          VoiceSettings(storage: voice.storage),
        ),
      ),
  ];

  /// The stored conversation record names one of [ids]. It is the route in
  /// use unless a ChatGPT account is active, which takes precedence.
  static Future<bool> _conversationRecord(
    ModelSettings model,
    List<String> ids,
  ) async {
    final draft = await model.readConversationDraft();
    return draft?['protocol'] == ModelProtocol.local.name &&
        ids.contains(draft?['model']);
  }

  @override
  Future<LocalModelUsage> usage(List<String> ids) async {
    final uses = <LocalModelUse>{};
    for (final (model, voice) in await _everySpace()) {
      if (await _conversationRecord(model, ids) &&
          await model.chatGpt.active() == null) {
        uses.add(LocalModelUse.conversation);
      }
      final draft = await voice.readDraft();
      if (draft == null) continue;
      if (draft.asrProvider == SpeechProvider.local &&
          ids.contains(draft.asr.model)) {
        uses.add(LocalModelUse.dictation);
      }
      if (draft.ttsProvider == SpeechProvider.local &&
          ids.contains(draft.tts.model)) {
        uses.add(LocalModelUse.readAloud);
      }
      if (draft.localFastLlm &&
          await voice.deletingEndsLocalCalls(ids.toSet())) {
        uses.add(LocalModelUse.calls);
      }
    }
    var ready = false;
    if (uses.contains(LocalModelUse.dictation) ||
        uses.contains(LocalModelUse.readAloud)) {
      try {
        // Released stages go back to the stock service (Gemini), which
        // resolves the key saved for its address.
        ready =
            await voice.credentials.resolve(
              const VoiceConfiguration().asr.endpoint,
            ) !=
            null;
      } catch (_) {}
    }
    return LocalModelUsage(uses, cloudVoiceReady: ready);
  }

  @override
  Future<void> release(List<String> ids) async {
    for (final (model, voice) in await _everySpace()) {
      if (await _conversationRecord(model, ids)) {
        if (await model.chatGpt.active() == null) {
          // The same path as 「改回体验模型」: no own model is selected after it.
          await model.clearConversationSelection();
        } else {
          // The record is dormant behind the active account; it must not come
          // back when the account is left.
          await model.dropDormantRecord();
        }
      }
      await voice.forgetLocalModels(ids.toSet());
    }
    // After the choices are gone, so a request that starts now cannot load
    // the model again; requests already under way end as cancelled.
    await runtime.unloadAll();
  }
}
