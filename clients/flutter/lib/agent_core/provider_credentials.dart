import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../space/space_storage.dart';
import 'model_client.dart';
import 'dev_key_seed.dart';
import 'model_presets.dart';

class ProviderCredential {
  const ProviderCredential({
    required this.id,
    required this.endpoint,
    required this.label,
    required this.key,
    this.protocol,
    this.auth = CredentialAuth.bearer,
  });
  final String id, endpoint, label, key;

  /// How [key] is sent. An account sign-in and a pasted key for the same
  /// address are separate records; a record without one is a pasted key.
  final CredentialAuth auth;

  /// The API this endpoint was saved with (a custom endpoint may speak
  /// Responses). Absent in older records, which read as the preset's protocol
  /// or Chat Completions.
  final ModelProtocol? protocol;
  Map<String, dynamic> toJson() => {
    'id': id,
    'endpoint': endpoint,
    'label': label,
    'key': key,
    if (protocol != null) 'protocol': protocol!.name,
    if (auth.isAccount) 'auth': auth.name,
  };
}

/// API keys of one Space (all Spaces in development builds); model
/// selections and OAuth accounts stay Space-scoped.
class ProviderCredentials {
  ProviderCredentials({
    this.storage = const FlutterSecureStorage(),
    this.readOnly = false,
    bool? shared,
  }) : shared = shared ?? sharedByDefault,
       _suffix = SpaceStorage.secureKey('');
  final FlutterSecureStorage storage;

  /// Development builds (`NOVA_DEV_KEYS`) share; tests switch it.
  static bool sharedByDefault = devKeysEnabled;

  /// One registry for every Space on this device: development builds only
  /// (`NOVA_DEV_KEYS`), so debugging does not mean pasting keys per Space.
  /// Otherwise each Space keeps its own keys, captured at construction: a
  /// later Space switch never moves an instance to another Space's keys.
  final bool shared;
  final String _suffix;

  /// [base] as this instance stores it: shared, or in its own Space.
  String _scoped(String base) => shared ? base : '$base$_suffix';
  String get _key => _scoped(storageKey);
  String get _aliasKey => _scoped(aliasKey);
  String get _noticeKey => _scoped(mergeNoticeKey);

  /// Whether a stored setting [key] (of [base]) is one this registry serves:
  /// every Space's when shared, else only its own Space's.
  bool _serves(String key, String base) => shared
      ? key == base || key.startsWith('$base.space.')
      : key == _scoped(base);

  /// For the headless scheduled-run engine. It runs in its own isolate, so the
  /// queue below cannot order its writes against the app's: it never writes.
  /// Migrations are applied in memory only, with the same outcome the app's own
  /// merge reaches, and saving or deleting a key fails. The foreground app, the
  /// only writer, persists the migrations.
  final bool readOnly;
  static const storageKey = 'nova.provider-credentials.v1';

  /// Set when [_mergeDuplicates] folded several keys into one; cleared by
  /// [takeMergeNotice].
  static const mergeNoticeKey = 'nova.provider-credentials.merged.v1';

  /// `{droppedId: keeperId}` for keys [_mergeDuplicates] folded away, so a
  /// setting another instance read before the merge still finds its key. No
  /// other unknown id resolves: a deleted key's references fail closed.
  static const aliasKey = 'nova.provider-credentials.aliases.v1';

  /// The merge aliases of the latest [_run], persisted ones plus (read-only)
  /// those computed in memory. [_run] calls are serialised, so this is the
  /// map for the registry the running body sees.
  Map<String, String> _aliases = {};
  static final Map<String, Future<void>> _tails = {};

  /// Fires after any key is saved or removed, wherever in the app that was.
  static final _changes = StreamController<void>.broadcast();
  static Stream<void> get changes => _changes.stream;

  static const _volcAsr = 'wss://openspeech.bytedance.com/api/v3/sauc/bigmodel';
  static const _volcTts =
      'wss://openspeech.bytedance.com/api/v3/tts/bidirection';
  static const volcengineAsrEndpoint = _volcAsr;
  static const volcengineTtsEndpoint = _volcTts;
  static const elevenLabsEndpoint = 'https://api.elevenlabs.io/v1';

  /// True for endpoints that only speak speech (websocket, Volcengine,
  /// ElevenLabs): they never offer a chat model. Groq, Together and Mistral
  /// also serve speech but are chat providers too, so they are not covered.
  static bool isSpeechEndpoint(String endpoint) =>
      endpoint.startsWith('ws:') ||
      endpoint.startsWith('wss:') ||
      endpoint == _volcAsr ||
      endpoint == _volcTts ||
      endpoint == elevenLabsEndpoint;

  /// Official scopes whose keys also work for a partner scope. Records keep
  /// their own endpoint (so older builds still read them); a key saved for one
  /// side is used by the other only when that side has none of its own.
  static const _partners = {_volcAsr: _volcTts, _volcTts: _volcAsr};
  static bool _covers(String stored, String scope) =>
      stored == scope || _partners[scope] == stored;

  /// [body] gets the migrated registry.
  Future<T> _run<T>(Future<T> Function(List<ProviderCredential> entries) body) {
    final old = _tails[_key];
    Future<T> execute() async {
      try {
        // [_migrate] records its setting rewrites here, so [_mergeDuplicates]
        // sees the same settings whether or not they were written. Sorted by
        // key: storage gives no stable order, and the order legacy keys are
        // imported in decides which duplicate is kept, so every reader (the
        // headless engine included) must import them in the same order.
        final records = SplayTreeMap.of(await storage.readAll());
        final entries = _load(records[_key]);
        _aliases = _loadAliases(records[_aliasKey]);
        await _migrateRegistries(entries, records);
        await _migrate(entries, records);
        await _mergeDuplicates(entries, records);
        return await body(entries);
      } on AgentFailure catch (failure) {
        if (failure.code == _readOnlyFailure) rethrow;
        throw const AgentFailure('provider_credentials_unavailable');
      } catch (_) {
        throw const AgentFailure('provider_credentials_unavailable');
      }
    }

    final result = old == null ? execute() : old.then((_) => execute());
    final tail = result.then<void>((_) {}, onError: (Object _) {});
    _tails[_key] = tail;
    unawaited(
      tail.whenComplete(() {
        if (identical(_tails[_key], tail)) _tails.remove(_key);
      }),
    );
    return result;
  }

  /// Only known official routes share a credential; custom paths remain exact.
  static String scopeForEndpoint(String endpoint) {
    final text = endpoint.trim();
    final uri = Uri.tryParse(text);
    final host = uri?.host.replaceAll('[', '').replaceAll(']', '');
    final loopback =
        host == 'localhost' ||
        (host != null && InternetAddress.tryParse(host)?.isLoopback == true);
    if (uri == null ||
        uri.host.isEmpty ||
        uri.authority.contains('@') ||
        uri.hasQuery ||
        uri.hasFragment ||
        text.length > 4096 ||
        RegExp(r'\s').hasMatch(text) ||
        !(['https', 'wss'].contains(uri.scheme) ||
            (loopback && ['http', 'ws'].contains(uri.scheme)))) {
      throw const AgentFailure('invalid_provider_endpoint');
    }
    final normalized = uri
        .replace(path: uri.path.replaceFirst(RegExp(r'/+$'), ''))
        .toString();
    const aliases = {
      'wss://dashscope.aliyuncs.com/api-ws/v1/realtime':
          'https://dashscope.aliyuncs.com/compatible-mode/v1',
      'wss://api.openai.com/v1/realtime': 'https://api.openai.com/v1',
      'wss://api.stepfun.com/v1/realtime': 'https://api.stepfun.com/v1',
      'https://generativelanguage.googleapis.com/v1beta':
          'https://generativelanguage.googleapis.com/v1beta/openai',
      'wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent':
          'https://generativelanguage.googleapis.com/v1beta/openai',
    };
    return aliases[normalized] ??
        ModelPreset.forEndpoint(normalized)?.endpoint ??
        normalized;
  }

  static const _readOnlyFailure = 'provider_credentials_read_only';

  /// Completes the one-time migrations. Anything that reads a stored setting
  /// holding a credential id awaits this first, so the id it reads is one the
  /// migrations have already settled.
  Future<void> ensureMigrated() => _run((_) async {});

  Future<List<ProviderCredential>> list() =>
      _run((entries) async => List.unmodifiable(entries));
  Future<ProviderCredential?> get(String id) =>
      _run((entries) async => entries.where((e) => e.id == id).firstOrNull);

  /// The credential [credentialId] names (whatever its [CredentialAuth]),
  /// or else the one saved for [endpoint] with [auth].
  Future<ProviderCredential?> resolve(
    String endpoint, {
    String? credentialId,
    CredentialAuth auth = CredentialAuth.bearer,
  }) => _run(
    (entries) async =>
        _resolveIn(entries, endpoint, credentialId, _aliases, auth),
  );

  static ProviderCredential? _resolveIn(
    List<ProviderCredential> entries,
    String endpoint,
    String? credentialId,
    Map<String, String> aliases, [
    CredentialAuth auth = CredentialAuth.bearer,
  ]) {
    final scope = scopeForEndpoint(endpoint);
    if (credentialId != null) {
      // An id merged away (perhaps by another instance since it was read)
      // means its keeper; any other missing id fails closed.
      ProviderCredential? byId(String? id) =>
          entries.where((e) => e.id == id).firstOrNull;
      final selected = byId(credentialId) ?? byId(aliases[credentialId]);
      return selected != null && _covers(selected.endpoint, scope)
          ? selected
          : null;
    }
    final same = entries.where((e) => e.auth == auth);
    // Doubao recognition and synthesis accept one big-model speech key.
    return same.where((e) => e.endpoint == scope).firstOrNull ??
        same.where((e) => _covers(e.endpoint, scope)).firstOrNull;
  }

  /// Unreadable aliases read as none: they only ever widen what resolves.
  static Map<String, String> _loadAliases(String? raw) {
    if (raw == null) return {};
    try {
      return {
        for (final e in (jsonDecode(raw) as Map).entries)
          if (e.key is String && e.value is String)
            e.key as String: e.value as String,
      };
    } catch (_) {
      return {};
    }
  }

  Future<void> _writeAliases() =>
      storage.write(key: _aliasKey, value: jsonEncode(_aliases));

  Future<ProviderCredential> save({
    String? id,
    required String endpoint,
    required String key,
    String? label,
    ModelProtocol? protocol,
    CredentialAuth auth = CredentialAuth.bearer,
  }) async {
    // The on-device model has no endpoint or key to keep. Checked before the
    // registry is opened, which would report any failure as unavailable.
    if (protocol == ModelProtocol.local) {
      throw const AgentFailure('invalid_model_settings');
    }
    return _save(id, endpoint, key, label, protocol, auth);
  }

  Future<ProviderCredential> _save(
    String? id,
    String endpoint,
    String key,
    String? label,
    ModelProtocol? protocol,
    CredentialAuth auth,
  ) => _run((entries) async {
    if (readOnly) throw const AgentFailure(_readOnlyFailure);
    final (value, changed) = _saveIn(
      entries,
      id: id,
      endpoint: endpoint,
      key: key,
      label: label,
      protocol: protocol,
      auth: auth,
    );
    if (changed) await _write(entries);
    return value;
  });

  /// Runs [body] on a staged copy of the registry: it saves and resolves keys
  /// in memory, then calls [CredentialTransaction.commit] to store them all in
  /// one write. If [body] fails after committing (say, writing the setting
  /// that uses the keys), the previous registry is written back, best effort.
  /// What [body] throws is rethrown unchanged.
  Future<T> transaction<T>(
    Future<T> Function(CredentialTransaction tx) body,
  ) async {
    if (readOnly) throw const AgentFailure(_readOnlyFailure);
    (Object, StackTrace)? failure;
    late T result;
    await _run((entries) async {
      final tx = CredentialTransaction._(this, List.of(entries));
      try {
        result = await body(tx);
      } catch (error, trace) {
        failure = (error, trace);
        if (tx._wrote) {
          try {
            await _write(entries);
          } catch (_) {}
        }
      }
    });
    if (failure case (final error, final trace)) {
      Error.throwWithStackTrace(error, trace);
    }
    return result;
  }

  /// [save] on [entries] in memory; also says whether anything changed.
  /// [auth] is part of the record's identity: a new [key] for [id] naming a
  /// record of another kind (a key typed over an account sign-in, say) does
  /// not edit it, the record for [endpoint] with [auth] is. An empty [key]
  /// keeps the named record's secret and so its kind (a protocol change).
  static (ProviderCredential, bool) _saveIn(
    List<ProviderCredential> entries, {
    String? id,
    required String endpoint,
    required String key,
    String? label,
    ModelProtocol? protocol,
    CredentialAuth auth = CredentialAuth.bearer,
  }) {
    // The on-device model has no endpoint or key to keep (also guards
    // [CredentialTransaction.save], whose failures reach the caller as is).
    if (protocol == ModelProtocol.local) {
      throw const AgentFailure('invalid_model_settings');
    }
    final requested = scopeForEndpoint(endpoint);
    final named = entries.where((e) => e.id == id).firstOrNull;
    if (id != null && named == null) {
      throw const AgentFailure('provider_credential_missing');
    }
    final byId = named != null && (named.auth == auth || key.isEmpty)
        ? named
        : null;
    if (byId != null) auth = byId.auth;
    bool kin(ProviderCredential e, String scope) =>
        e.endpoint == scope && e.auth == auth;
    // Editing a shared key from its partner side keeps the record where it is.
    final scope = byId != null && _covers(byId.endpoint, requested)
        ? byId.endpoint
        : requested;
    // One key per provider: a key typed for a provider that already has one
    // replaces it in place, so every setting that refers to it keeps working.
    final existing = byId ?? entries.where((e) => kin(e, scope)).firstOrNull;
    if (entries.any((e) => kin(e, scope) && e != existing)) {
      throw const AgentFailure('provider_credential_conflict');
    }
    final secret = key.isEmpty && existing?.endpoint == scope
        ? existing!.key
        : key;
    _validateKey(secret);
    // `chatgptResponses` is the ChatGPT account route (OAuth, a fixed
    // endpoint), never an API-key endpoint, so it is not recorded; the record
    // keeps whatever API it had before.
    final chosen = protocol == ModelProtocol.chatgptResponses ? null : protocol;
    if (id == null &&
        existing != null &&
        existing.key == secret &&
        (chosen == null || existing.protocol == chosen)) {
      return (existing, false);
    }
    final value = ProviderCredential(
      id: existing?.id ?? newSpaceId(),
      endpoint: scope,
      label: label?.trim().isNotEmpty == true
          ? label!.trim()
          : existing?.label ??
                (auth.isAccount
                        ? ModelPreset.forAccount(auth)
                        : ModelPreset.forEndpoint(scope))
                    ?.name ??
                scope,
      key: secret,
      protocol:
          chosen ?? (existing?.endpoint == scope ? existing?.protocol : null),
      auth: auth,
    );
    if (existing != null) {
      entries[entries.indexOf(existing)] = value;
    } else {
      entries.add(value);
    }
    return (value, true);
  }

  /// True once after older duplicate keys were merged, so the person can be
  /// told; the flag is cleared as it is read. The flag is written before the
  /// merged registry, so it survives a crash between the two; it is only
  /// reported once the registry really holds one key per provider.
  Future<bool> takeMergeNotice() => _run((entries) async {
    if (readOnly || await storage.read(key: _noticeKey) == null) {
      return false;
    }
    final scopes = entries.map((e) => (e.endpoint, e.auth)).toSet();
    if (scopes.length != entries.length) return false;
    await storage.delete(key: _noticeKey);
    return true;
  });

  Future<void> delete(String id) => _run((entries) async {
    if (readOnly) throw const AgentFailure(_readOnlyFailure);
    entries.removeWhere((e) => e.id == id);
    await _write(entries);
    // Ids merged into the deleted key go with it.
    final before = _aliases.length;
    _aliases.removeWhere((_, keeper) => keeper == id);
    if (_aliases.length != before) await _writeAliases();
  });

  /// Whether [key] can be stored, so a screen can name the problem before
  /// saving ([_run] reports every failure inside it as unavailable).
  static bool acceptsKey(String key) {
    try {
      _validateKey(key);
      return true;
    } on AgentFailure {
      return false;
    }
  }

  static void _validateKey(String key) {
    if (key.trim().isEmpty ||
        key.length > 8192 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(key)) {
      throw const AgentFailure('invalid_provider_key');
    }
  }

  List<ProviderCredential> _load(String? raw) {
    if (raw == null) return [];
    final value = jsonDecode(raw) as Map;
    if (value['version'] != 1) throw const FormatException('invalid_registry');
    final ids = <String>{};
    return (value['credentials'] as List).map((v) {
      final entry = ProviderCredential(
        id: v['id'] as String,
        // An address a provider has since moved from, or a full request
        // address an earlier build kept for what is now a preset, reads as
        // today's address; duplicates that makes are merged afterwards. Only
        // an address that is not valid at all makes the registry unreadable.
        endpoint: scopeForEndpoint(v['endpoint'] as String),
        label: v['label'] as String,
        key: v['key'] as String,
        protocol: _storedProtocol(v['protocol']),
        auth: CredentialAuth.parse(v['auth']),
      );
      if (entry.id.isEmpty || !ids.add(entry.id)) {
        throw const FormatException('invalid_registry');
      }
      _validateKey(entry.key);
      return entry;
    }).toList();
  }

  /// Unknown or missing values read as "not recorded", never as an error.
  static ModelProtocol? _storedProtocol(Object? name) =>
      name == ModelProtocol.chatCompletions.name
      ? ModelProtocol.chatCompletions
      : name == ModelProtocol.responses.name
      ? ModelProtocol.responses
      : null;

  Future<void> _write(List<ProviderCredential> entries) async {
    await storage.write(
      key: _key,
      value: jsonEncode({
        'version': 1,
        'credentials': entries.map((e) => e.toJson()).toList(),
      }),
    );
    _changes.add(null);
  }

  /// Shared (development): every Space's registry folds into the device one.
  /// Per Space: the device-wide registry an earlier build kept moves into the
  /// first Space that opens it; the other Spaces start without its keys.
  Future<void> _migrateRegistries(
    List<ProviderCredential> entries,
    Map<String, String> records,
  ) async {
    final oldKeys = shared
        ? records.keys.where((key) => key.startsWith('$storageKey.space.'))
        : [
            if (_key != storageKey && records.containsKey(storageKey))
              storageKey,
          ];
    if (oldKeys.isEmpty) return;
    for (final key in oldKeys.toList()) {
      for (final entry in _load(records[key])) {
        final existing = entries.where((e) => e.id == entry.id).firstOrNull;
        if (existing == null) {
          entries.add(entry);
        } else if (jsonEncode(existing.toJson()) !=
            jsonEncode(entry.toJson())) {
          throw const FormatException('conflicting_credential_id');
        }
      }
    }
    if (!shared) {
      _aliases = {..._loadAliases(records[aliasKey]), ..._aliases};
    }
    // Preserve IDs; keys sharing an endpoint are merged by [_mergeDuplicates].
    if (readOnly) return;
    await _write(entries);
    if (!shared) {
      await _writeAliases();
      await storage.delete(key: aliasKey);
    }
    for (final key in oldKeys.toList()) {
      await storage.delete(key: key);
    }
  }

  Future<void> _migrate(
    List<ProviderCredential> entries,
    Map<String, String> records,
  ) async {
    final rewrites = <String, Map<String, dynamic>>{};
    var registryChanged = false;
    for (final record in records.entries) {
      final configKey = record.key;
      final model = _serves(configKey, 'nova.dart-model.v1');
      final voice = _serves(configKey, 'nova.voice.v1');
      if (!model && !voice) continue;
      Map<String, dynamic> value;
      try {
        value = jsonDecode(record.value) as Map<String, dynamic>;
      } catch (_) {
        continue;
      }
      var changed = false;
      void migrate(Map<String, dynamic> service, String label) {
        final secret = service['key'];
        if (secret is! String || secret.isEmpty) return;
        if (service['credentialId'] == null) {
          String scope;
          try {
            scope = scopeForEndpoint(service['endpoint'] as String);
            _validateKey(secret);
          } on AgentFailure {
            return; // Preserve malformed legacy secrets for explicit repair.
          }
          var credential = entries
              .where(
                (e) =>
                    e.endpoint == scope && !e.auth.isAccount && e.key == secret,
              )
              .firstOrNull;
          if (credential == null) {
            credential = ProviderCredential(
              // Never stored when read-only, so derived: the same legacy key
              // gets the same id on every read.
              id: readOnly
                  ? sha256
                        .convert(utf8.encode('$scope\n$secret'))
                        .toString()
                        .substring(0, 48)
                  : newSpaceId(),
              endpoint: scope,
              label:
                  '${ModelPreset.forEndpoint(scope)?.name ?? scope} · $label',
              key: secret,
            );
            entries.add(credential);
            registryChanged = true;
          }
          service['credentialId'] = credential.id;
        }
        service.remove('key');
        changed = true;
      }

      if (model && value['endpoint'] is String) {
        migrate(value, '对话');
      } else if (voice && value['version'] == 1) {
        for (final slot in ['integrated', 'asr', 'tts', 'fastLlm']) {
          final service = value[slot];
          if (service is Map<String, dynamic> &&
              service['endpoint'] is String) {
            migrate(
              service,
              {
                'integrated': '端到端语音',
                'asr': '语音识别',
                'tts': '语音合成',
                'fastLlm': '前脑',
              }[slot]!,
            );
          }
        }
      }
      if (changed) rewrites[configKey] = value;
    }
    for (final record in rewrites.entries) {
      records[record.key] = jsonEncode(record.value);
    }
    if (readOnly) return;
    // Never remove a legacy secret until the full registry write has succeeded.
    if (registryChanged) await _write(entries);
    for (final record in rewrites.entries) {
      await storage.write(key: record.key, value: jsonEncode(record.value));
    }
  }

  bool _isModelConfig(String key) => _serves(key, 'nova.dart-model.v1');
  bool _isSupportConfig(String key) => _serves(key, 'nova.model-support.v1');
  bool _isVoiceConfig(String key) => _serves(key, 'nova.voice.v1');
  static const _voiceSlots = ['integrated', 'asr', 'tts', 'fastLlm'];

  /// Older builds kept several keys per endpoint; now there is one. For each
  /// endpoint the key a conversation model uses is kept (else the newest) and
  /// every stored setting pointing at a dropped key is pointed at the keeper.
  /// Settings are rewritten before the registry: the keeper is in both the old
  /// and the new registry, so a crash at any point leaves every reference
  /// valid, and the next run computes the same plan and finishes it.
  /// [records] holds the settings as [_migrate] left them, written or not, so
  /// a read-only run keeps the same keys as the app's own run.
  Future<void> _mergeDuplicates(
    List<ProviderCredential> entries,
    Map<String, String> records,
  ) async {
    final groups = <(String, CredentialAuth), List<ProviderCredential>>{};
    for (final entry in entries) {
      groups.putIfAbsent((entry.endpoint, entry.auth), () => []).add(entry);
    }
    if (groups.values.every((group) => group.length == 1)) return;
    final configs = <String, Map<String, dynamic>>{};
    for (final record in records.entries) {
      if (!_isModelConfig(record.key) &&
          !_isSupportConfig(record.key) &&
          !_isVoiceConfig(record.key)) {
        continue;
      }
      try {
        configs[record.key] = jsonDecode(record.value) as Map<String, dynamic>;
      } catch (_) {
        // Unreadable settings hold no reference this can repair.
      }
    }
    final chat = {
      for (final config in configs.entries)
        if (_isModelConfig(config.key)) config.value['credentialId'],
    };
    final keeperOf = <String, String>{};
    for (final group in groups.values) {
      if (group.length < 2) continue;
      final keeper = group.lastWhere(
        (e) => chat.contains(e.id),
        orElse: () => group.last,
      );
      for (final entry in group) {
        if (entry != keeper) keeperOf[entry.id] = keeper.id;
      }
    }
    // Earlier aliases follow their keeper if it is dropped now.
    _aliases = {
      for (final alias in _aliases.entries)
        alias.key: keeperOf[alias.value] ?? alias.value,
      ...keeperOf,
    };
    if (readOnly) {
      // Settings still naming a dropped key resolve to the keeper by alias.
      entries.removeWhere((e) => keeperOf.containsKey(e.id));
      return;
    }
    for (final config in configs.entries) {
      var changed = false;
      void repoint(Object? service) {
        if (service is! Map<String, dynamic>) return;
        final keeper = keeperOf[service['credentialId']];
        if (keeper == null) return;
        service['credentialId'] = keeper;
        changed = true;
      }

      if (_isVoiceConfig(config.key)) {
        _voiceSlots.map((slot) => config.value[slot]).forEach(repoint);
      } else {
        repoint(config.value);
      }
      if (changed) {
        await storage.write(key: config.key, value: jsonEncode(config.value));
      }
    }
    // The aliases and notice go first: written after the registry, a crash
    // between the two would lose them for good, since the next run finds
    // nothing to merge.
    await _writeAliases();
    await storage.write(key: _noticeKey, value: '1');
    entries.removeWhere((e) => keeperOf.containsKey(e.id));
    await _write(entries);
  }
}

/// A staged registry handed to [ProviderCredentials.transaction].
class CredentialTransaction {
  CredentialTransaction._(this._owner, this._entries);
  final ProviderCredentials _owner;
  final List<ProviderCredential> _entries;
  var _changed = false, _wrote = false;

  /// [ProviderCredentials.resolve] against the staged keys.
  ProviderCredential? resolve(String endpoint, {String? credentialId}) =>
      ProviderCredentials._resolveIn(
        _entries,
        endpoint,
        credentialId,
        _owner._aliases,
      );

  /// [ProviderCredentials.save] into the staged keys; nothing is stored yet.
  ProviderCredential save({
    String? id,
    required String endpoint,
    required String key,
  }) {
    final (value, changed) = ProviderCredentials._saveIn(
      _entries,
      id: id,
      endpoint: endpoint,
      key: key,
    );
    _changed |= changed;
    return value;
  }

  /// Stores every staged change in one write.
  Future<void> commit() async {
    if (!_changed || _wrote) return;
    _wrote = true;
    try {
      await _owner._write(_entries);
    } catch (_) {
      throw const AgentFailure('provider_credentials_unavailable');
    }
  }
}
