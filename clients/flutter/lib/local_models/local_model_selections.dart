import '../agent_core/model_client.dart';
import '../agent_core/model_settings.dart';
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

/// The saved choices that point at on-device models, so deleting a model can
/// say what it changes and undo those choices before any file goes.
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

  final ModelSettings model;
  final VoiceSettings voice;
  final LocalRuntime? _runtime;
  LocalRuntime get runtime => _runtime ?? LocalRuntime.instance;

  /// The stored conversation record names one of [ids]. It is the route in
  /// use unless a ChatGPT account is active, which takes precedence.
  Future<bool> _conversationRecord(List<String> ids) async {
    final draft = await model.readConversationDraft();
    return draft?['protocol'] == ModelProtocol.local.name &&
        ids.contains(draft?['model']);
  }

  @override
  Future<LocalModelUsage> usage(List<String> ids) async {
    final uses = <LocalModelUse>{};
    if (await _conversationRecord(ids) &&
        await model.chatGpt.active() == null) {
      uses.add(LocalModelUse.conversation);
    }
    final draft = await voice.readDraft();
    if (draft != null) {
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
    if (await _conversationRecord(ids)) {
      final account = (await model.chatGpt.active())?['client_id'] as String?;
      if (account == null) {
        // The same path as 「改回体验模型」: no own model is selected after it.
        await model.clearConversationSelection();
      } else {
        // The record is dormant behind the active account; it must not come
        // back when the account is left. Drop only the record, keeping the
        // account in use throughout.
        await _dropDormantRecord(account);
      }
    }
    await voice.forgetLocalModels(ids.toSet());
    // After the choices are gone, so a request that starts now cannot load
    // the model again; requests already under way end as cancelled.
    await runtime.unloadAll();
  }

  Future<void> _dropDormantRecord(String account) async {
    final snapshot = await model.snapshotConversationSelection();
    if (snapshot case (
      modelKey: final String modelKey,
      accountsKey: final String accountsKey,
      spaceId: final String? spaceId,
      api: _,
      active: _,
    )) {
      await model.restoreConversationSelection((
        modelKey: modelKey,
        accountsKey: accountsKey,
        spaceId: spaceId,
        api: null,
        active: account,
      ));
      return;
    }
    await model.clearConversationSelection();
    await model.chatGpt.select(account);
  }
}
