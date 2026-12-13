import '../space/space_storage.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../agent/local_agent.dart';
import '../local_models/local_model_catalog.dart' show offeredLocalLlmId;
import 'model_client.dart';
import 'chatgpt_accounts.dart';
import 'provider_credentials.dart';
import 'subscription_accounts.dart';

enum ModelPurpose { conversationText, support, voice }

/// The voice purpose's model when a Gemini key is saved (the runtime's
/// `RECOMMENDED_VOICE_MODEL`).
/// Whether [a] and [b] reach the same model at the same address: a fallback
/// to the same one would only fail again.
bool sameModel(ModelConfiguration a, ModelConfiguration b) =>
    a.endpoint == b.endpoint && a.model == b.model;

const geminiOpenAiEndpoint =
    'https://generativelanguage.googleapis.com/v1beta/openai';
const recommendedVoiceModel = 'gemini-4-hydrogen';

/// Who writes in the persona's voice: [auto] picks the recommended Gemini
/// model when a Gemini key is saved, else the support route; [gemini] asks
/// for it outright (still falling back without a key); [conversation] never
/// uses Gemini and follows the support route.
enum VoiceChoice { auto, gemini, conversation }

class ModelSettings {
  ModelSettings({
    this.storage = const FlutterSecureStorage(),
    this.native = const NativeLocalAgent(),
    this.headless = false,
  }) : credentials = ProviderCredentials(storage: storage, readOnly: headless),
       chatGpt = ChatGptAccounts(storage: storage);
  final ProviderCredentials credentials;
  final ChatGptAccounts chatGpt;
  final FlutterSecureStorage storage;
  final LocalAgent native;
  final bool headless;
  String? _projection;

  Map<String, String> get _nativeScope => {'space_id': ?_spaceId};

  static final _projectionTails = <String, Future<void>>{};

  // Bumped before every selection write, so a read() that straddles one
  // (say an Undo rolled back) resolves the route again.
  static final _epochs = <String, int>{};
  int get _epoch => _epochs[_scopedKey] ?? 0;
  void _bump() => _epochs[_scopedKey] = _epoch + 1;

  // Validate queued writes against the selection after an in-flight reset.
  Future<void> _serializeProjection(Future<void> Function() action) {
    final result = (_projectionTails[_scopedKey] ?? Future<void>.value()).then(
      (_) => action(),
    );
    final tail = result.then<void>((_) {}, onError: (Object _) {});
    _projectionTails[_scopedKey] = tail;
    unawaited(
      tail.whenComplete(() {
        if (identical(_projectionTails[_scopedKey], tail)) {
          _projectionTails.remove(_scopedKey);
        }
      }),
    );
    return result;
  }

  Future<void> clearNativeChatGpt() => _serializeProjection(() async {
    _projection = null;
    await native.call('clearChatGptSettings', _nativeScope);
  });

  Future<void> useApiKey() async {
    _bump();
    await chatGpt.useApiKey();
    _changed();
    await clearNativeChatGpt();
    final config = await readApiKey();
    if (config != null) {
      await _projectApiKey(config);
    }
  }

  final String _scopedKey = SpaceStorage.secureKey(storageKey);
  final String _supportKey = SpaceStorage.secureKey(supportStorageKey);
  final String _voiceKey = SpaceStorage.secureKey(voiceStorageKey);
  final String _lastCloudKey = SpaceStorage.secureKey(lastCloudStorageKey);
  static const lastCloudStorageKey = 'nova.dart-model.last-cloud.v1';
  static const supportStorageKey = 'nova.model-support.v1';
  static const voiceStorageKey = 'nova.model-voice.v1';
  static final _changes = StreamController<String>.broadcast(sync: true);
  Stream<void> get changes =>
      _changes.stream.where((key) => key == _scopedKey).map((_) {});
  void _changed() => _changes.add(_scopedKey);

  /// An unset support route follows the current conversation, including OAuth,
  /// but never the on-device model: background and profile work must not run
  /// there, so that case reads as "no model" and callers report it unconfigured.
  Future<ModelConfiguration?> readForPurpose(ModelPurpose purpose) async {
    if (purpose == ModelPurpose.conversationText) return read();
    if (purpose == ModelPurpose.voice) {
      // What NearSide says outside a live turn: the recommended Gemini model
      // when a Gemini key is saved, else the support route. No other
      // provider's key is borrowed.
      final choice = await readVoiceChoice();
      if (choice == VoiceChoice.conversation ||
          (choice == VoiceChoice.auto && await chatsOnDevice())) {
        return readForPurpose(ModelPurpose.support);
      }
      final gemini = await credentials.resolve(geminiOpenAiEndpoint);
      if (gemini != null && !gemini.auth.isAccount) {
        return ModelConfiguration(
          endpoint: geminiOpenAiEndpoint,
          model: recommendedVoiceModel,
          key: await _freshKey(gemini),
          protocol: ModelProtocol.chatCompletions,
          auth: gemini.auth,
        );
      }
      return readForPurpose(ModelPurpose.support);
    }
    final draft = await readSupportDraft();
    if (draft == null) {
      final conversation = await read();
      return conversation?.isLocal == true ? null : conversation;
    }
    try {
      final protocol = ModelProtocol.values.byName(draft['protocol'] as String);
      if (protocol == ModelProtocol.chatgptResponses ||
          protocol == ModelProtocol.local) {
        throw const AgentFailure('invalid_model_settings');
      }
      final credential = await credentials.resolve(
        draft['endpoint'] as String,
        credentialId: draft['credentialId'] as String,
      );
      if (credential == null) {
        throw const AgentFailure('provider_credential_missing');
      }
      return ModelConfiguration(
        endpoint: draft['endpoint'] as String,
        model: draft['model'] as String,
        key: await _freshKey(credential),
        protocol: protocol,
        auth: credential.auth,
      );
    } on AgentFailure {
      rethrow;
    } catch (_) {
      throw const AgentFailure('model_settings_unavailable');
    }
  }

  /// The saved voice choice; anything unreadable reads as automatic.
  Future<VoiceChoice> readVoiceChoice() async {
    try {
      final raw = await storage.read(key: _voiceKey);
      return VoiceChoice.values.asNameMap()[raw] ?? VoiceChoice.auto;
    } catch (_) {
      return VoiceChoice.auto;
    }
  }

  Future<void> saveVoiceChoice(VoiceChoice choice) async {
    if (choice == VoiceChoice.auto) {
      await storage.delete(key: _voiceKey);
    } else {
      await storage.write(key: _voiceKey, value: choice.name);
    }
    _changed();
  }

  /// Whether the conversation runs on the on-device model: the user kept
  /// their text on the phone, so automatic choices do not reach for a cloud
  /// model on their own.
  Future<bool> chatsOnDevice() async {
    try {
      return (await read())?.isLocal == true;
    } catch (_) {
      return false;
    }
  }

  /// Whether a Gemini key is saved, so the recommended voice model can run.
  Future<bool> hasGeminiKey() async {
    final gemini = await credentials.resolve(geminiOpenAiEndpoint);
    return gemini != null && !gemini.auth.isAccount;
  }

  /// This editable selection contains references only, never API or OAuth keys.
  Future<Map<String, dynamic>?> readSupportDraft() async {
    try {
      await credentials.ensureMigrated();
      final raw = await storage.read(key: _supportKey);
      return raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      throw const AgentFailure('model_settings_unavailable');
    }
  }

  Future<void> saveSupport({
    required String endpoint,
    required String model,
    required String credentialId,
    ModelProtocol protocol = ModelProtocol.chatCompletions,
  }) async {
    if (protocol == ModelProtocol.chatgptResponses ||
        protocol == ModelProtocol.local) {
      throw const AgentFailure('invalid_model_settings');
    }
    final address = endpoint.trim();
    final credential = await credentials.resolve(
      address,
      credentialId: credentialId,
    );
    if (credential == null) {
      throw const AgentFailure('provider_credential_missing');
    }
    final value = ModelConfiguration(
      endpoint: address,
      model: model.trim(),
      key: credential.key,
      protocol: protocol,
    );
    await storage.write(
      key: _supportKey,
      value: jsonEncode({
        'endpoint': value.endpoint,
        'model': value.model,
        'protocol': value.protocol.name,
        'credentialId': credential.id,
      }),
    );
    _changed();
  }

  Future<void> resetSupport() async {
    await storage.delete(key: _supportKey);
    _changed();
  }

  static const storageKey = 'nova.dart-model.v1';
  final String? _spaceId = SpaceStorage.scope?.id;

  Future<bool> hasConversationSelection() async =>
      await chatGpt.active() != null ||
      await storage.read(key: _scopedKey) != null;

  Future<void> clearConversationSelection() => _serializeProjection(() async {
    if (!headless) {
      await native.call('clearModelSettings', _nativeScope);
    }
    _projection = null;
    _bump();
    await storage.delete(key: _scopedKey);
    await chatGpt.useApiKey();
    _changed();
  });

  /// Drops the stored record while a ChatGPT account is the route in use. The
  /// account, signed in or not, and the native settings stay as they are.
  Future<void> dropDormantRecord() => _serializeProjection(() async {
    _bump();
    await storage.delete(key: _scopedKey);
    _changed();
  });

  /// Drops the stored API record when it still uses [endpoint]'s key, or
  /// with [credentialId] that very credential (read and dropped in one queued
  /// step, so a newer selection is never lost). An active ChatGPT account
  /// stays in use; without one the conversation goes back to the trial model,
  /// as [clearConversationSelection] does.
  Future<void> clearApiRecordFor(String endpoint, {String? credentialId}) =>
      _serializeProjection(() async {
        final record = await _readRecord();
        final address = record?['endpoint'];
        if (address is! String ||
            record!['protocol'] == ModelProtocol.local.name ||
            ProviderCredentials.scopeForEndpoint(address) !=
                ProviderCredentials.scopeForEndpoint(endpoint) ||
            (credentialId != null && record['credentialId'] != credentialId)) {
          return;
        }
        if (!headless && await chatGpt.active() == null) {
          await native.call('clearModelSettings', _nativeScope);
          _projection = null;
        }
        _bump();
        await storage.delete(key: _scopedKey);
        _changed();
      });

  Future<ModelConfiguration?> read() async {
    final config = await _read(retry: true);
    if (config == null || config.isLocal) return config;
    return config.withThinking(
      await thinkingFor(config.endpoint, config.model),
    );
  }

  static const thinkingStorageKey = 'nova.thinking-level.v1';
  final String _thinkingKey = SpaceStorage.secureKey(thinkingStorageKey);
  static String _thinkingId(String endpoint, String model) =>
      '${endpoint.trim()}|${model.trim()}';

  /// Throws when storage cannot be read, so a write never replaces the other
  /// models' levels with one entry.
  Future<Map<String, dynamic>> _thinkingLevels() async {
    final raw = await storage.read(key: _thinkingKey);
    final value = raw == null ? null : jsonDecode(raw);
    return value is Map ? Map<String, dynamic>.from(value) : {};
  }

  /// The thinking level the user chose for [model] at [endpoint]; auto when
  /// none was chosen or it cannot be read.
  Future<ThinkingLevel> thinkingFor(String endpoint, String model) async {
    try {
      return ThinkingLevel.parse(
        (await _thinkingLevels())[_thinkingId(endpoint, model)],
      );
    } catch (_) {
      return ThinkingLevel.auto;
    }
  }

  Future<void> setThinking(
    String endpoint,
    String model,
    ThinkingLevel level,
  ) async {
    final levels = await _thinkingLevels();
    final id = _thinkingId(endpoint, model);
    if (level == ThinkingLevel.auto) {
      levels.remove(id);
    } else {
      levels[id] = level.name;
    }
    await storage.write(key: _thinkingKey, value: jsonEncode(levels));
    _changed();
  }

  Future<ModelConfiguration?> _read({
    required bool retry,
    bool allowRefresh = true,
  }) async {
    final epoch = _epoch;
    try {
      final account = await chatGpt.active();
      if (account != null) {
        final credentials = await chatGpt.credentials(
          allowRefresh: allowRefresh && !headless,
        );
        if (credentials['client_id'] != account['client_id']) {
          throw const AgentFailure('chatgpt_account_changed');
        }
        Future<void> validateSelection() async {
          final selected = await chatGpt.active();
          if (selected == null ||
              selected['client_id'] != credentials['client_id'] ||
              selected['model'] != credentials['model'] ||
              selected['access_token'] != credentials['access_token']) {
            throw const AgentFailure('chatgpt_account_changed');
          }
        }

        await validateSelection();
        if (credentials['model'] is! String) {
          throw const AgentFailure('chatgpt_model_required');
        }
        final config = ModelConfiguration(
          endpoint: chatGptResource,
          model: credentials['model'] as String,
          key: credentials['access_token'] as String,
          protocol: ModelProtocol.chatgptResponses,
        );
        final projection = jsonEncode(config.toJson());
        if (!headless && _projection != projection) {
          await _serializeProjection(() async {
            await validateSelection();
            if (_projection == projection) return;
            await native.call('saveModelSettings', {
              ...config.toJson(),
              ..._nativeScope,
              'expires_at': credentials['expires_at'],
            });
            _projection = projection;
          });
        }
        await validateSelection();
        return config;
      }
      final config = await readApiKey(allowRefresh: allowRefresh);
      // An account that became active while the API record was read (Undo
      // restores the account before the record), or any selection write
      // meanwhile (an Undo rolled back, even to nothing), means the answer
      // may be stale:
      // resolve the route again, once.
      if ((config != null && await chatGpt.active() != null) ||
          _epoch != epoch) {
        if (retry) {
          return await _read(retry: false, allowRefresh: allowRefresh);
        }
        throw const AgentFailure('chatgpt_account_changed');
      }
      return config;
    } on AgentFailure {
      rethrow;
    } catch (_) {
      throw const AgentFailure('model_settings_unavailable');
    }
  }

  Future<Map<String, dynamic>?> _readRecord() async {
    await credentials.ensureMigrated();
    final raw = await storage.read(key: _scopedKey);
    return raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>?> readConversationDraft() => _readRecord();

  /// The API record of the cloud model [useLocal] last left, as stored (no
  /// key). Null when there is none, or it was a ChatGPT account.
  Future<Map<String, dynamic>?> readLastCloudRecord() async {
    try {
      final raw = await storage.read(key: _lastCloudKey);
      if (raw == null) return null;
      final saved = jsonDecode(raw) as Map;
      // A ChatGPT account was the route left; the API record under it is
      // dormant and not what the user was chatting with.
      if (saved['active'] != null) return null;
      final api = saved['api'];
      return api is String ? jsonDecode(api) as Map<String, dynamic> : null;
    } catch (_) {
      return null;
    }
  }

  /// What selects the conversation model in this Space: the stored API record
  /// verbatim and which ChatGPT account was active (never its tokens, which
  /// may rotate before Undo), with the keys they were read from. Null when
  /// nothing is selected. Opaque to callers; hand it back to
  /// [restoreConversationSelection].
  Future<Object?> snapshotConversationSelection() async {
    await credentials.ensureMigrated();
    final api = await storage.read(key: _scopedKey);
    final active = (await chatGpt.active())?['client_id'] as String?;
    if (api == null && active == null) return null;
    return (
      modelKey: _scopedKey,
      accountsKey: chatGpt.resolvedStorageKey,
      spaceId: _spaceId,
      api: api,
      active: active,
    );
  }

  /// Makes [clientId] the active ChatGPT account (none when null) in the
  /// latest stored accounts document, leaving every token as it is now. Fails
  /// if that account is gone or signed out.
  Future<void> _selectAccount(String? clientId) async {
    if (clientId != null) return chatGpt.select(clientId);
    // Nothing to undo: a sign-in in progress is left alone.
    if (await chatGpt.active() != null) await chatGpt.useApiKey();
  }

  /// Puts back a [snapshotConversationSelection] in the Space it was taken in.
  /// The account choice is made first and the API record written second, as a
  /// dormant raw write, so an API route that was not in use is never live, not
  /// even between writes. If any step fails (say the account was signed out
  /// meanwhile), the selection is put back as it was before this call and the
  /// error is rethrown. With [onlyIfCleared] (Undo of a clear) it fails with
  /// `conversation_selection_changed` if a model was picked meanwhile; with
  /// [onlyIfLocal] (back from the on-device model) it fails the same way
  /// unless the on-device model is still the selection when the write runs.
  Future<void> restoreConversationSelection(
    Object snapshot, {
    bool onlyIfCleared = false,
    bool onlyIfLocal = false,
  }) async {
    if (snapshot
        is! ({
          String modelKey,
          String accountsKey,
          String? spaceId,
          String? api,
          String? active,
        })) {
      throw ArgumentError.value(snapshot, 'snapshot');
    }
    // Keys are resolved when this instance is built, so it addresses the
    // snapshot's Space whatever Space is ambient when Undo runs.
    if (snapshot.modelKey != _scopedKey ||
        snapshot.accountsKey != chatGpt.resolvedStorageKey ||
        snapshot.spaceId != _spaceId) {
      throw StateError('conversation_snapshot_space_mismatch');
    }
    String? beforeApi, beforeActive;
    var restored = 0;
    // Back to the state before this call: the API record first, so it is never
    // the route while a restored account is still active. Each step is tried
    // even when the other fails: a write that failed forward usually fails
    // again here, and its key never changed. Only the account choice is put
    // back, so tokens rotated meanwhile are kept.
    Future<void> rollBack() async {
      _bump();
      try {
        await storage.write(key: snapshot.modelKey, value: beforeApi);
      } catch (_) {}
      try {
        await _selectAccount(beforeActive);
      } catch (_) {
        // The original failure is what the caller reports.
      } finally {
        _projection = null;
        _changed();
        ChatGptAccounts.changes.add(null);
      }
    }

    await _serializeProjection(() async {
      beforeApi = await storage.read(key: snapshot.modelKey);
      beforeActive = (await chatGpt.active())?['client_id'] as String?;
      if (onlyIfCleared && (beforeApi != null || beforeActive != null)) {
        throw StateError('conversation_selection_changed');
      }
      if (onlyIfLocal &&
          (beforeActive != null ||
              beforeApi == null ||
              (jsonDecode(beforeApi!) as Map)['protocol'] !=
                  ModelProtocol.local.name)) {
        throw StateError('conversation_selection_changed');
      }
      _bump();
      try {
        await _selectAccount(snapshot.active);
        await storage.write(key: snapshot.modelKey, value: snapshot.api);
      } catch (_) {
        await rollBack();
        rethrow;
      }
      _projection = null;
      restored = _epoch;
      _changed();
      ChatGptAccounts.changes.add(null);
    });
    if (headless) return;
    try {
      // Projects whichever route is now active; an API record behind an
      // active account is never sent. No token refresh: a network hiccup must
      // not undo the Undo.
      await syncNative(allowRefresh: false);
    } catch (e) {
      // The projection is a cache; the next foreground read() refreshes it.
      if (e is AgentFailure &&
          (e.code == 'chatgpt_foreground_refresh_required' ||
              e.code == 'kimi_code_foreground_refresh_required')) {
        return;
      }
      // Only what this Undo wrote: a model picked since stays.
      await _serializeProjection(() async {
        if (_epoch == restored) await rollBack();
      });
      try {
        await syncNative();
      } catch (_) {}
      rethrow;
    }
  }

  /// A signed-in account's token, renewed when it is about to expire; a
  /// pasted key as is.
  /// Without [allowRefresh] (Undo) an expired Kimi token is reported, never
  /// renewed over the network.
  Future<String> _freshKey(
    ProviderCredential credential, {
    bool allowRefresh = true,
  }) => SubscriptionAccounts(
    this,
  ).freshKey(credential, canWrite: allowRefresh && !headless);

  Future<ModelConfiguration?> readApiKey({bool allowRefresh = true}) async {
    try {
      final value = await _readRecord();
      if (value == null) return null;
      if (value['protocol'] == ModelProtocol.local.name) {
        return ModelConfiguration(
          endpoint: localModelEndpoint,
          model: offeredLocalLlmId(value['model'] as String),
          key: '',
          protocol: ModelProtocol.local,
        );
      }
      final endpoint = value['endpoint'] as String;
      final credential = await credentials.resolve(
        endpoint,
        credentialId: value['credentialId'] as String?,
      );
      if (credential == null) {
        throw const AgentFailure('provider_credential_missing');
      }
      return ModelConfiguration(
        endpoint: endpoint,
        model: value['model'] as String,
        key: await _freshKey(credential, allowRefresh: allowRefresh),
        protocol: ModelProtocol.values.byName(
          value['protocol'] as String? ?? 'chatCompletions',
        ),
        auth: credential.auth,
      );
    } on AgentFailure {
      rethrow;
    } catch (_) {
      throw const AgentFailure('model_settings_unavailable');
    }
  }

  /// Without [allowRefresh] (Undo) the check read never renews a token.
  Future<void> _projectApiKey(
    ModelConfiguration config, {
    bool allowRefresh = true,
  }) => _serializeProjection(() async {
    final projection = jsonEncode(config.toJson());
    if (_projection == projection || await chatGpt.active() != null) return;
    final current = await readApiKey(allowRefresh: allowRefresh);
    if (jsonEncode(current?.toJson()) != projection) return;
    // Native tasks cannot use the on-device model; they see no model.
    if (config.isLocal) {
      await native.call('clearModelSettings', _nativeScope);
    } else {
      await native.call('saveModelSettings', {
        ...config.toJson(),
        ..._nativeScope,
      });
    }
    _projection = projection;
  });

  /// Credential edits do not change the selected conversation or OAuth mode.
  Future<void> refreshApiKeyProjection([String? changedCredentialId]) async {
    _changed();
    if (headless || await chatGpt.active() != null) return;
    if (changedCredentialId != null &&
        (await _readRecord())?['credentialId'] != changedCredentialId) {
      return;
    }
    final config = await readApiKey();
    if (config != null) await _projectApiKey(config);
  }

  /// Native task settings are a cache; shared keys may change in another Space.
  Future<void> syncNative({bool allowRefresh = true}) async {
    try {
      final config = await _read(retry: true, allowRefresh: allowRefresh);
      if (config == null) {
        await native.call('clearModelSettings', _nativeScope);
      } else if (config.protocol != ModelProtocol.chatgptResponses) {
        await _projectApiKey(config, allowRefresh: allowRefresh);
      }
    } on AgentFailure {
      await native.call('clearModelSettings', _nativeScope);
      rethrow;
    }
  }

  /// Selects [model] at [endpoint] for conversations. A non-empty [key] is
  /// stored as a credential of kind [auth] (a pasted key unless an account
  /// sign-in says otherwise); an empty one reuses [credentialId], or else the
  /// credential of kind [auth] for [endpoint].
  Future<void> save({
    required String endpoint,
    required String model,
    required String key,
    String? credentialId,
    ModelProtocol protocol = ModelProtocol.chatCompletions,
    CredentialAuth auth = CredentialAuth.bearer,
  }) async {
    if (protocol == ModelProtocol.local) {
      throw const AgentFailure('invalid_model_settings');
    }
    final address = endpoint.trim();
    final old = await _readRecord();
    final sameScope =
        old != null &&
        old['protocol'] != ModelProtocol.local.name &&
        ProviderCredentials.scopeForEndpoint(old['endpoint'] as String) ==
            ProviderCredentials.scopeForEndpoint(address);
    // A credential of another kind is never written over: a key typed where
    // an account is signed in is a key of its own, and the account's model
    // picker never lands on a pasted key.
    ProviderCredential? credential;
    if (credentialId != null) {
      credential = await credentials.resolve(
        address,
        credentialId: credentialId,
      );
      if (key.isNotEmpty && credential?.auth != auth) credential = null;
    } else if (sameScope) {
      final previous = await credentials.resolve(
        address,
        credentialId: old['credentialId'] as String?,
      );
      if (previous?.auth == auth) credential = previous;
    }
    if (credential == null && (credentialId == null || key.isNotEmpty)) {
      credential = await credentials.resolve(address, auth: auth);
    }
    final kind = key.isEmpty ? credential?.auth ?? auth : auth;
    final value = ModelConfiguration(
      endpoint: address,
      protocol: protocol,
      model: model.trim(),
      key: key.isEmpty ? credential?.key ?? '' : key,
      auth: kind,
    );
    try {
      // The credential also records the protocol, so the provider list can
      // reopen a custom endpoint with the API it was saved with.
      final saved = key.isEmpty && credential!.protocol == protocol
          ? credential
          : await credentials.save(
              id: credential?.id,
              endpoint: address,
              key: key,
              protocol: protocol,
              auth: kind,
            );
      // Dart is authoritative; a failed projection is visible and can be retried.
      // Queued with Undo, so neither overwrites the other halfway.
      await _serializeProjection(() async {
        _bump();
        await storage.write(
          key: _scopedKey,
          value: jsonEncode({
            'endpoint': value.endpoint,
            'model': value.model,
            'protocol': value.protocol.name,
            'credentialId': saved.id,
          }),
        );
        await chatGpt.useApiKey();
        _projection = null;
      });
      _changed();
      await _projectApiKey(value);
    } catch (_) {
      throw const AgentFailure('model_settings_projection_failed');
    }
  }

  /// Selects the on-device model [modelId] (a catalog id) for conversations.
  /// Like [useApiKey] it leaves ChatGPT account mode; no credential is involved.
  Future<void> useLocal(String modelId) async {
    // Remember the cloud route being left, so the chat can switch back to it.
    final current = await snapshotConversationSelection();
    if (current
        case (
          :final String? api,
          :final String? active,
          modelKey: _,
          accountsKey: _,
          spaceId: _,
        )
        when active != null ||
            (api != null &&
                (jsonDecode(api) as Map)['protocol'] !=
                    ModelProtocol.local.name)) {
      await storage.write(
        key: _lastCloudKey,
        value: jsonEncode({'api': api, 'active': active}),
      );
    }
    final value = ModelConfiguration(
      endpoint: localModelEndpoint,
      model: modelId.trim(),
      key: '',
      protocol: ModelProtocol.local,
    );
    await _serializeProjection(() async {
      _bump();
      await storage.write(
        key: _scopedKey,
        value: jsonEncode({
          'endpoint': value.endpoint,
          'model': value.model,
          'protocol': value.protocol.name,
        }),
      );
      await chatGpt.useApiKey();
      _projection = null;
    });
    _changed();
    await clearNativeChatGpt();
    await _projectApiKey(value);
  }

  Future<bool> _onLocal() async =>
      await chatGpt.active() == null &&
      (await _readRecord())?['protocol'] == ModelProtocol.local.name;

  /// Switches the conversation back to the cloud route that [useLocal] last
  /// left, in this Space. True with nothing changed when a cloud model is
  /// already in use (chosen since, say). False with nothing changed when no
  /// model is selected at all. False, with nothing changed, when
  /// there is none or it no longer works (its account signed out, its
  /// credential deleted).
  Future<bool> useLastCloud() async {
    if (!await _onLocal()) return hasConversationSelection();
    final raw = await storage.read(key: _lastCloudKey);
    if (raw == null) return false;
    try {
      final saved = jsonDecode(raw) as Map;
      final api = saved['api'] as String?;
      final active = saved['active'] as String?;
      if (active == null) {
        final record = jsonDecode(api!) as Map;
        if (record['protocol'] == ModelProtocol.local.name ||
            await credentials.resolve(
                  record['endpoint'] as String,
                  credentialId: record['credentialId'] as String?,
                ) ==
                null) {
          return false;
        }
      }
      // Checked again inside the serialized write: a pick or a clear queued
      // meanwhile wins.
      await restoreConversationSelection((
        modelKey: _scopedKey,
        accountsKey: chatGpt.resolvedStorageKey,
        spaceId: _spaceId,
        api: api,
        active: active,
      ), onlyIfLocal: true);
      return true;
    } on StateError catch (error) {
      if (error.message != 'conversation_selection_changed') return false;
      try {
        return await hasConversationSelection();
      } catch (_) {
        return false;
      }
    } catch (_) {
      return false;
    }
  }
}
