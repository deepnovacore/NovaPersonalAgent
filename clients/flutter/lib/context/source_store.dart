import 'dart:convert';
import '../connectors/feishu/message_text.dart';
import 'package:flutter/foundation.dart';
import '../personal/local_life.dart';
import '../personal/life_reducer.dart';

/// Content age is independent of access retention. Legacy rows retain their
/// original deadline until fetched again; opening a cache never refreshes access.
int sourceAccessTime(Map message) =>
    (message['fetched_at'] ?? message['created_at']) as int;
DateTime sourceAccessExpiry(Map message) => DateTime.fromMillisecondsSinceEpoch(
  sourceAccessTime(message),
  isUtc: true,
).add(const Duration(days: 30));

Map<String, dynamic> _copySourceMessage(Map<String, dynamic> message) =>
    message.values.any((value) => value is Map || value is List)
    ? copyJson(message)
    : Map<String, dynamic>.from(message);

Map<String, dynamic> _decodeSourceSnapshot(String raw) {
  final value = jsonDecode(raw) as Map<String, dynamic>;
  if (value['version'] != 1) throw StateError('source_schema');
  return value;
}

bool _largeSourceSnapshot(Map<String, dynamic> data) {
  var count = 0, characters = 0;
  for (final message in (data['messages'] as Map).values) {
    final text = message['text'];
    if (text is String) characters += text.length;
    if (++count >= 256 || characters >= 65536) return true;
  }
  return false;
}

({
  String? encoded,
  String previousEncoded,
  int revision,
  bool processingChanged,
  bool permissionChanged,
})
_prepareSourceWrite(
  ({Map<String, dynamic> previous, Map<String, dynamic> next, int maxBytes})
  input,
) {
  final previous = input.previous, next = input.next;
  if (lifeFingerprint(next) == lifeFingerprint(previous)) {
    return (
      encoded: null,
      previousEncoded: '',
      revision: previous['revision'] as int,
      processingChanged: false,
      permissionChanged: false,
    );
  }
  final processingChanged =
      SourceStore._processingFingerprint(next) !=
      SourceStore._processingFingerprint(previous);
  final permissionChanged =
      SourceStore._processingFingerprint({...next, 'messages': {}}) !=
      SourceStore._processingFingerprint({...previous, 'messages': {}});
  final revision = (previous['revision'] as int) + (processingChanged ? 1 : 0);
  final encoded = jsonEncode({...next, 'revision': revision});
  if (utf8.encode(encoded).length > input.maxBytes) {
    throw StateError('source_storage_full');
  }
  return (
    encoded: encoded,
    previousEncoded: jsonEncode(previous),
    revision: revision,
    processingChanged: processingChanged,
    permissionChanged: permissionChanged,
  );
}

List<Map<String, dynamic>> _readSourceEvidence(
  ({Map<String, dynamic> data, int cutoff}) input,
) {
  final selected = input.data['sources'] as Map;
  final byChat = <String, List<Map<String, dynamic>>>{};
  for (final message in (input.data['messages'] as Map).values) {
    if (message['status'] != 'available' ||
        !selected.containsKey(message['chat_id']) ||
        sourceAccessTime(message) <= input.cutoff) {
      continue;
    }
    byChat
        .putIfAbsent(message['chat_id'] as String, () => [])
        .add(_copySourceMessage(message as Map<String, dynamic>));
  }
  // Preserve the previous input order for equal timestamps and run aliases.
  return <Map<String, dynamic>>[
    for (final id in selected.keys) ...?byChat[id],
  ]..sort((a, b) => (a['created_at'] as int).compareTo(b['created_at'] as int));
}

/// Bounded encrypted snapshots in production. A page and checkpoint commit
/// together; storage exhaustion stops ingestion without advancing the cursor.
class SourceStore extends ChangeNotifier {
  SourceStore(
    this.persistence, {
    DateTime Function()? now,
    this.onInvalidated,
    this.onContentChanged,
    this.maxBytes = 16 * 1024 * 1024,
    this.defaultAllowed,
  }) : now = now ?? DateTime.now;

  /// Board feishu-scope-1213: whether reading may grant the model its
  /// default consent (the Space's 「开始整理」). Unset: always.
  final bool Function()? defaultAllowed;
  final Future<void> Function()? onInvalidated;
  final Future<void> Function()? onContentChanged;
  final LifePersistence persistence;
  final int maxBytes;
  final DateTime Function() now;
  Map<String, dynamic> _data = {
    'version': 1,
    'history_policy': 'fetch-v1',
    'identity': null,
    'generation': 0,
    'revision': 0,
    'processing_revision': 0,
    'sources': {},
    'tombstones': {},
    'grants': {},
    'messages': {},
  };
  Future<void> _tail = Future.value();
  bool _disposed = false;

  /// Changes whenever anything stored changes: every write and every open
  /// replaces the snapshot whole (never mutates it), so a reader that
  /// derives a value from it can keep that value until this differs.
  Object get contentToken => _data;
  int get revision => _data['revision'] as int;
  int get processingRevision => _data['processing_revision'] as int;
  String? get identity => _data['identity'] as String?;
  int get generation => _data['generation'] as int;
  List<String> get sources =>
      (_data['sources'] as Map).keys.cast<String>().toList();
  bool get allAccessible => _data['chat_scope'] != 'selected';
  bool excluded(String id) => (_data['tombstones'] as Map).containsKey(id);

  /// The chats the user removed, which selecting every chat leaves out.
  List<String> get excludedChats =>
      (_data['tombstones'] as Map).keys.cast<String>().toList();

  /// Whether selecting every accessible chat has nothing left to do for [id]:
  /// its whole history is selected already, or the user removed it.
  bool isSelectedAll(String id) =>
      excluded(id) || (_data['sources'] as Map)[id]?['full_history'] == true;

  /// Whole-store writes queued so far; a test counts the ones a no-op skips.
  @visibleForTesting
  int writes = 0;

  /// A chat's name as last listed, so a read can name it after a restart.
  String? chatName(String id) => (_data['chat_names'] as Map?)?[id] as String?;

  /// Remembers the names of listed chats (`chat_id`, `name`); bounded.
  Future<void> rememberChatNames(Iterable<Map> chats) => _write((data) {
    final names = Map<String, dynamic>.from(
      data['chat_names'] as Map? ?? const {},
    );
    for (final chat in chats) {
      final id = chat['chat_id'], name = chat['name'];
      if (id is String && name is String && name.trim().isNotEmpty) {
        names.remove(id);
        names[id] = name.length <= 120 ? name : name.substring(0, 120);
      }
    }
    final keep = names.entries.toList();
    data['chat_names'] = Map.fromEntries(
      keep.length <= 2000 ? keep : keep.sublist(keep.length - 2000),
    );
  });
  Future<void> setAllAccessible(bool value) => _write((data) {
    data['chat_scope'] = value ? 'all' : 'selected';
  });
  Future<void> open() async {
    final raw = await persistence.read();
    if (raw != null) {
      _data = raw.length >= 65536
          ? await compute(_decodeSourceSnapshot, raw)
          : _decodeSourceSnapshot(raw);
    }
    await _write((data) {
      if (data['history_policy'] == 'fetch-v1') return;
      // Upgrade the previous implicit 30-day default once. Keep messages for
      // deduplication, pauses and exclusions; explicit selected ranges survive.
      if (data['chat_scope'] != 'selected') {
        for (final source in (data['sources'] as Map).values) {
          source['from'] = DateTime.utc(1970).toIso8601String();
          source['history_from'] = source['from'];
          source['full_history'] = true;
          source['page_token'] = null;
          source['window_end'] = null;
          source['read_through'] = null;
          source['seen_pages'] = <String>[];
          source['scope_revision'] = (source['scope_revision'] as int) + 1;
        }
      }
      data['grants'] = {};
      data['processing_revision'] = (data['processing_revision'] as int) + 1;
      data['history_policy'] = 'fetch-v1';
    });
  }

  // Processing scope follows evidence and permission, not ingestion cursors.
  // Duplicate fetches can renew source access without invalidating paid work.
  static String _processingFingerprint(Map<String, dynamic> data) {
    final view = Map<String, dynamic>.from(data)..remove('revision');
    const cursorFields = {
      'from',
      'page_token',
      'window_end',
      'read_through',
      'seen_pages',
      'history_refresh_pending',
      'scope_revision',
      'head',
      'order',
      'invalid_records',
      'metadata_revision',
      'metadata',
    };
    view['sources'] = {
      for (final entry in (data['sources'] as Map).entries)
        entry.key: {
          for (final item in (entry.value as Map).entries)
            if (!cursorFields.contains(item.key)) item.key: item.value,
          // Legacy scopes retain their original boundary until migration.
          if (!(entry.value as Map).containsKey('history_from'))
            'history_from': entry.value['from'],
        },
    };
    view['messages'] = {
      for (final entry in (data['messages'] as Map).entries)
        entry.key: {
          for (final item in (entry.value as Map).entries)
            if (item.key != 'fetched_at') item.key: item.value,
        },
    };
    return lifeFingerprint(view);
  }

  Future<void> _write(
    void Function(Map<String, dynamic>) change, {
    bool refreshExpired = false,
    void Function()? authorize,
  }) {
    writes++;
    final result = _tail.then((_) async {
      if (_disposed) throw StateError('source_disposed');
      authorize?.call();
      final metadata = Map<String, dynamic>.from(_data)..remove('messages');
      // Stored rows are replaced whole, never mutated; outgoing reads copy them.
      final next = copyJson(metadata)
        ..['messages'] = Map<String, dynamic>.from(_data['messages'] as Map);
      // Pin legacy selection boundaries before any cursor advances. The old
      // fingerprint uses this same fallback, so migration preserves paid work.
      for (final source in (next['sources'] as Map).values) {
        source['history_from'] ??= source['from'];
      }
      _committing = null;
      change(next);
      _prune(next, refreshExpired: refreshExpired);
      final input = (previous: _data, next: next, maxBytes: maxBytes);
      final prepared = _largeSourceSnapshot(_data) || _largeSourceSnapshot(next)
          ? await compute(_prepareSourceWrite, input)
          : _prepareSourceWrite(input);
      if (_disposed) throw StateError('source_disposed');
      authorize?.call();
      final encoded = prepared.encoded;
      if (encoded == null) {
        _commitRequests();
        return;
      }
      next['revision'] = prepared.revision;
      await persistence.write(encoded);
      try {
        authorize?.call();
      } catch (error, stack) {
        // The queue still owns the prior snapshot; never publish a page whose
        // authorization changed while encrypted storage was writing it.
        await persistence.write(prepared.previousEncoded);
        Error.throwWithStackTrace(error, stack);
      }
      _data = next;
      _commitRequests();
      if (prepared.processingChanged) {
        await (prepared.permissionChanged
                ? onInvalidated
                : onContentChanged ?? onInvalidated)
            ?.call();
      }
      if (!_disposed) notifyListeners();
    });
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<void> bind(String? identity, int generation) => _write((data) {
    if (data['identity'] != identity || data['generation'] != generation) {
      data['identity'] = identity;
      data['generation'] = generation;
      data['sources'] = {};
      data['messages'] = {};
      data['grants'] = {};
      data['tombstones'] = {};
      data.remove('chat_names');
      data['chat_scope'] = 'all';
      data['processing_revision'] = (data['processing_revision'] as int) + 1;
    }
  });
  Future<void> select(
    String id,
    DateTime from, {
    String? expectedIdentity,
    int? expectedGeneration,
    bool requireAllAccessible = false,
    bool updateRange = false,
    void Function()? authorize,
  }) => _write((data) {
    _checkSelection(data, expectedIdentity, expectedGeneration);
    if (_selectInto(data, id, from, requireAllAccessible, updateRange)) {
      _selectionChanged(data);
    }
  }, authorize: authorize);

  /// Selects every chat of [ids] whose whole history is wanted, in one write:
  /// many chats chosen together must not each copy the whole store.
  Future<void> selectMany(
    Iterable<String> ids,
    DateTime from, {
    String? expectedIdentity,
    int? expectedGeneration,
    void Function()? authorize,
  }) => _write((data) {
    _checkSelection(data, expectedIdentity, expectedGeneration);
    var changed = false;
    for (final id in ids) {
      // Removed by the user while this waited: leave it out, choose the rest.
      if ((data['tombstones'] as Map).containsKey(id)) continue;
      changed = _selectInto(data, id, from, true, false) || changed;
    }
    if (changed) _selectionChanged(data);
  }, authorize: authorize);

  void _checkSelection(
    Map<String, dynamic> data,
    String? expectedIdentity,
    int? expectedGeneration,
  ) {
    if (expectedGeneration != null &&
        (data['identity'] != expectedIdentity ||
            data['generation'] != expectedGeneration)) {
      throw StateError('stale_source');
    }
  }

  void _selectionChanged(Map<String, dynamic> data) {
    data['grants'] = {};
    data['processing_revision'] = (data['processing_revision'] as int) + 1;
  }

  /// Selects [id] in [data]; returns whether anything changed.
  bool _selectInto(
    Map<String, dynamic> data,
    String id,
    DateTime from,
    bool requireAllAccessible,
    bool updateRange,
  ) {
    if (requireAllAccessible &&
        (data['chat_scope'] == 'selected' ||
            (data['tombstones'] as Map).containsKey(id))) {
      throw StateError('stale_source');
    }
    if (data['identity'] == null ||
        id.isEmpty ||
        id.length > 200 ||
        from.isAfter(now())) {
      throw StateError('invalid_source');
    }
    final existing = data['sources'][id];
    final expandHistory =
        requireAllAccessible && existing?['full_history'] != true;
    if (existing != null && !updateRange && !expandHistory) return false;
    if (updateRange) {
      (data['messages'] as Map).removeWhere(
        (_, message) =>
            message['chat_id'] == id &&
            message['created_at'] < from.millisecondsSinceEpoch,
      );
    }
    data['sources'][id] = {
      'scope_revision':
          (existing?['scope_revision'] as int? ??
              data['tombstones'][id] as int? ??
              0) +
          1,
      'paused': expandHistory && (existing?['paused'] == true),
      'from': from.toUtc().toIso8601String(),
      'history_from': from.toUtc().toIso8601String(),
      'full_history': requireAllAccessible,
      'metadata_revision': existing == null ? 1 : existing['metadata_revision'],
      'seen_pages': <String>[],
      'page_token': null,
      'window_end': null,
      'read_through': null,
    };
    return true;
  }

  Future<void> pause(String id, bool paused) => _write((data) {
    final source = data['sources'][id];
    if (source == null) throw StateError('source_missing');
    source['paused'] = paused;
    source['scope_revision'] = (source['scope_revision'] as int) + 1;
  });
  Future<void> remove(String id) => _write((data) {
    final source = (data['sources'] as Map).remove(id);
    if (source == null) return;
    data['tombstones'][id] = source['scope_revision'];
    (data['messages'] as Map).removeWhere((_, item) => item['chat_id'] == id);
    data['grants'] = {};
    data['processing_revision'] = (data['processing_revision'] as int) + 1;
  });
  Map<String, dynamic> checkpoint(String id) {
    final source = _data['sources'][id];
    if (source == null) throw StateError('source_missing');
    return copyJson(source);
  }

  Future<void> prepareWindow(
    String id,
    DateTime end, {
    bool head = false,
    void Function()? authorize,
  }) => _write((data) {
    final source = data['sources'][id];
    if (source == null ||
        source['paused'] == true ||
        data['identity'] == null) {
      throw StateError('source_paused');
    }
    if (source['metadata_revision'] != 1) {
      final boundary = DateTime.parse(source['history_from'] ?? source['from']);
      final recent = end.subtract(const Duration(days: 14));
      source['metadata'] ??= {
        'from': (recent.isBefore(boundary) ? boundary : recent)
            .toUtc()
            .toIso8601String(),
        'page_token': null,
        'window_end': end.toUtc().toIso8601String(),
        'seen_pages': <String>[],
        'order': 'desc',
      };
      return;
    }
    if (head && source['head'] == null) {
      final base = source['read_through'] ?? source['window_end'];
      if (base == null) throw StateError('source_missing_window');
      final overlap = DateTime.parse(base).subtract(const Duration(minutes: 1));
      final boundary = DateTime.parse(source['history_from'] ?? source['from']);
      source['head'] = {
        'from': (overlap.isBefore(boundary) ? boundary : overlap)
            .toUtc()
            .toIso8601String(),
        'page_token': null,
        'window_end': null,
        'seen_pages': <String>[],
        'order': 'desc',
      };
    }
    final cursor = head ? source['head'] : source;
    // Existing opaque tokens are tied to their original ascending window.
    cursor['order'] = cursor['window_end'] == null
        ? 'desc'
        : cursor['order'] ?? 'asc';
    cursor['window_end'] ??= end.toUtc().toIso8601String();
  }, authorize: authorize);

  Map<String, dynamic> fence(String id, {bool head = false}) {
    final source = checkpoint(id);
    if (source['paused'] == true || identity == null) {
      throw StateError('source_paused');
    }
    final metadata = source['metadata'] != null;
    final cursor = metadata
        ? source['metadata'] as Map
        : head
        ? source['head'] as Map
        : source;
    return {
      'identity': identity,
      'generation': generation,
      'chat_id': id,
      'scope_revision': source['scope_revision'],
      'head': head,
      'metadata': metadata,
      'page_token': cursor['page_token'],
      'from': cursor['from'],
      'window_end': cursor['window_end'],
      'order': cursor['order'],
    };
  }

  void _validateFence(
    Map<String, dynamic> data,
    Map<String, dynamic> expected,
  ) {
    final source = data['sources'][expected['chat_id']];
    final cursor = expected['metadata'] == true
        ? (source?['metadata'])
        : expected['head'] == true
        ? (source?['head'])
        : source;
    if (data['identity'] != expected['identity'] ||
        data['generation'] != expected['generation'] ||
        source == null ||
        cursor == null ||
        source['paused'] == true ||
        source['scope_revision'] != expected['scope_revision'] ||
        cursor['page_token'] != expected['page_token'] ||
        cursor['from'] != expected['from'] ||
        cursor['window_end'] != expected['window_end'] ||
        cursor['order'] != expected['order']) {
      throw StateError('stale_source');
    }
  }

  Future<void> ingestPage(
    Map<String, dynamic> expected,
    List<dynamic> messages, {
    required String? nextPage,
    required DateTime windowEnd,
    int? request,
    void Function()? authorize,
  }) {
    final order = request ?? nextRequest();
    return _writeUnlessEmpty(messages.isEmpty, (data) {
      _validateFence(data, expected);
      final source = data['sources'][expected['chat_id']];
      final cursor = expected['metadata'] == true
          ? source['metadata']
          : expected['head'] == true
          ? source['head']
          : source;
      if (messages.length > 50 ||
          nextPage == '' ||
          (nextPage != null &&
              (nextPage == expected['page_token'] ||
                  (cursor['seen_pages'] as List? ?? []).contains(nextPage)))) {
        throw StateError('invalid_page');
      }
      for (final raw in messages) {
        _putMessage(data, source, expected['chat_id'] as String, raw, order);
      }
      final seen = List<String>.from(cursor['seen_pages'] as List? ?? []);
      if (nextPage != null) seen.add(nextPage);
      cursor['seen_pages'] = nextPage == null ? <String>[] : seen;
      cursor['page_token'] = nextPage;
      cursor['window_end'] = nextPage == null
          ? null
          : windowEnd.toUtc().toIso8601String();
      if (nextPage == null) {
        cursor['read_through'] = windowEnd.toUtc().toIso8601String();
        if (expected['metadata'] == true) {
          source['metadata_revision'] = 1;
          source.remove('metadata');
        } else if (expected['head'] == true) {
          final overlap = windowEnd.subtract(const Duration(minutes: 1));
          final boundary = DateTime.parse(
            source['history_from'] ?? source['from'],
          );
          cursor['from'] = (overlap.isBefore(boundary) ? boundary : overlap)
              .toUtc()
              .toIso8601String();
          if (source['page_token'] == null &&
              source['window_end'] == null &&
              windowEnd.isAfter(DateTime.parse(source['from']))) {
            source['from'] = windowEnd.toUtc().toIso8601String();
            source['read_through'] = source['from'];
          }
        } else {
          final headThrough = DateTime.tryParse(
            source['head']?['read_through'] as String? ?? '',
          );
          final through = headThrough != null && headThrough.isAfter(windowEnd)
              ? headThrough
              : windowEnd;
          source['read_through'] = through.toUtc().toIso8601String();
          source['from'] = source['read_through'];
        }
      }
    }, authorize);
  }

  /// Stores what an on-demand read listed for [chatId] in a window (12-12),
  /// without moving any collection cursor: the background scan goes on as
  /// it was. The chat must still be selected under the same identity,
  /// generation and scope as when the read began.
  Future<void> ingestWindow(
    String chatId,
    List<dynamic> messages, {
    required String? expectedIdentity,
    required int expectedGeneration,
    required int expectedScopeRevision,
    required int request,
    void Function()? authorize,
  }) => _writeUnlessEmpty(messages.isEmpty, (data) {
    final source = data['sources'][chatId];
    if (data['identity'] != expectedIdentity ||
        data['generation'] != expectedGeneration ||
        source == null ||
        source['paused'] == true ||
        source['scope_revision'] != expectedScopeRevision) {
      throw StateError('stale_source');
    }
    if (messages.length > 50) throw StateError('invalid_page');
    for (final raw in messages) {
      _putMessage(data, source, chatId, raw, request);
    }
  }, authorize);

  /// A page that lists nothing and leaves every cursor where it is changes
  /// nothing: tried first on a copy without the messages, so it skips the
  /// whole-store copy and fingerprint. Throws as [change] would.
  Future<void> _writeUnlessEmpty(
    bool empty,
    void Function(Map<String, dynamic>) change,
    void Function()? authorize,
  ) {
    if (!empty) return _write(change, authorize: authorize);
    final probe = _tail.then((_) {
      if (_disposed) throw StateError('source_disposed');
      authorize?.call();
      final data = copyJson(
        Map<String, dynamic>.from(_data)..remove('messages'),
      );
      final before = jsonEncode(data);
      change(data..['messages'] = <String, dynamic>{});
      // Expired messages still on disk: the write's prune must run.
      final cutoff = _expiryCutoff();
      return jsonEncode(data..remove('messages')) == before &&
          !(_data['messages'] as Map).values.any(
            (message) => sourceAccessTime(message) <= cutoff,
          );
    });
    _tail = probe.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return probe.then((same) async {
      if (!same) await _write(change, authorize: authorize);
    });
  }

  /// Which request each message's stored copy came from, in this process:
  /// a background page and an on-demand window may list the same message,
  /// and the reply to the older request must not undo the newer one (a
  /// deletion, an edit). Recorded only once a write is stored; not persisted,
  /// as the race lives only while both run.
  final _requests = <String, int>{};
  Map<String, int>? _committing;
  int _requestOrder = 0;

  /// Orders a Feishu request: take one just before asking.
  int nextRequest() => ++_requestOrder;

  void _commitRequests() {
    final done = _committing;
    _committing = null;
    if (done != null) _requests.addAll(done);
    // Forget messages no longer stored (expired, removed, another account).
    final messages = _data['messages'] as Map;
    if (_requests.length > messages.length + 1000) {
      _requests.removeWhere((id, _) => !messages.containsKey(id));
    }
  }

  /// Stores one listed Feishu message of [chatId] (a page's or a window's)
  /// from [request] (see [nextRequest]).
  void _putMessage(
    Map<String, dynamic> data,
    Map source,
    String chatId,
    Object? raw,
    int request,
  ) {
    if (raw is Map && raw['chat_id'] != null && raw['chat_id'] != chatId) {
      throw StateError('invalid_message_chat');
    }
    if (raw is! Map ||
        raw['message_id'] is! String ||
        (raw['message_id'] as String).isEmpty) {
      source['invalid_records'] = (source['invalid_records'] as int? ?? 0) + 1;
      return;
    }
    final timestamp = int.tryParse('${raw['create_time']}');
    if (timestamp == null ||
        timestamp < 0 ||
        timestamp >
            now().add(const Duration(minutes: 5)).millisecondsSinceEpoch) {
      source['invalid_records'] = (source['invalid_records'] as int? ?? 0) + 1;
      return;
    }
    String? text;
    var tooLarge = false;
    if (raw['deleted'] != true) {
      try {
        text = feishuMessageText(raw);
      } on FormatException catch (error) {
        tooLarge = const {
          'feishu_message_too_large',
          'feishu_message_structure_limit',
        }.contains(error.message);
      }
    }
    final id = lifeFingerprint({
      'identity': identity,
      'chat_id': chatId,
      'message_id': raw['message_id'],
    });
    final sender = raw['sender'] is Map ? raw['sender'] as Map : null;
    // What NearSide's own Feishu app sent (its notification cards) is not a
    // fresh observation of the world: the identity is brand:app_id:tenant:
    // open_id, so the configured app is its second part.
    final appId = identity?.split(':').elementAtOrNull(1);
    if (sender?['id_type'] == 'app_id' &&
        sender?['id'] is String &&
        appId != null &&
        appId.isNotEmpty &&
        sender!['id'] == appId) {
      (data['messages'] as Map).remove(id);
      return;
    }
    final senderId = sender?['id_type'] == 'open_id' && sender?['id'] is String
        ? sender!['id'] as String
        : null;
    final senderType = const ['user', 'app'].contains(sender?['sender_type'])
        ? sender!['sender_type'] as String
        : 'unknown';
    final self = senderId != null && senderId == identity?.split(':').last;
    final mentions = raw['mentions'];
    final mentionIds = mentions is List
        ? mentions
              .whereType<Map>()
              .map((item) => item['id'])
              .whereType<String>()
              .where((id) => id.startsWith('ou_'))
              .take(50)
              .toList()
        : <String>[];
    final mention = self
        ? 'none'
        : mentions is! List
        ? 'unknown'
        : mentions.whereType<Map>().any(
            (item) =>
                (item['id_type'] == null || item['id_type'] == 'open_id') &&
                item['id'] == identity?.split(':').last,
          )
        ? 'direct'
        : mentions.whereType<Map>().any((item) => item['id'] == 'all')
        ? 'all'
        : 'none';
    final newer = _committing?[id] ?? _requests[id];
    if (newer != null && newer > request) return;
    (_committing ??= {})[id] = request;
    data['messages'][id] = {
      'evidence_id': id,
      'identity': identity,
      'chat_id': chatId,
      'message_id': raw['message_id'],
      'created_at': timestamp,
      'fetched_at': now().millisecondsSinceEpoch,
      'text': text,
      'sender_id': senderId,
      'sender_type': senderType,
      'mention': mention,
      'mention_ids': mentionIds,
      for (final key in [
        'parent_id',
        'root_id',
        'thread_id',
        'upper_message_id',
      ])
        if (raw[key] is String &&
            (raw[key] as String).isNotEmpty &&
            (raw[key] as String).length <= 256)
          key: raw[key],
      'relation': senderType == 'app'
          ? 'app'
          : self
          ? 'self'
          : mention == 'direct'
          ? 'addressed'
          : senderId != null
          ? 'participant'
          : 'unknown',
      'status': raw['deleted'] == true
          ? 'deleted'
          : tooLarge
          ? 'too_large'
          : text != null
          ? 'available'
          : const [
              'text',
              'post',
              'interactive',
            ].contains(raw['msg_type'] ?? raw['message_type'])
          ? 'missing_body'
          : 'unsupported_type',
    };
  }

  int _expiryCutoff() =>
      now().subtract(const Duration(days: 30)).millisecondsSinceEpoch;

  void _prune(Map<String, dynamic> data, {bool refreshExpired = false}) {
    final cutoff = _expiryCutoff();
    final expiredChats = <String>{};
    (data['messages'] as Map).removeWhere((_, message) {
      if (sourceAccessTime(message) > cutoff) return false;
      expiredChats.add(message['chat_id'] as String);
      return true;
    });
    // Erase expired content immediately, but never rewrite a page's committed
    // cursor. Refresh history at the next explicit prune/collection boundary,
    // after any resumed pagination completes.
    for (final id in expiredChats) {
      final source = data['sources'][id];
      if (source != null) source['history_refresh_pending'] = true;
    }
    if (!refreshExpired) return;
    for (final source in (data['sources'] as Map).values) {
      if (source['history_refresh_pending'] != true ||
          source['page_token'] != null) {
        continue;
      }
      source.remove('history_refresh_pending');
      source['from'] = source['history_from'] ?? source['from'];
      source['page_token'] = null;
      source['window_end'] = null;
      source['read_through'] = null;
      source['seen_pages'] = <String>[];
      source['scope_revision'] = (source['scope_revision'] as int) + 1;
    }
  }

  Future<void> prune() => _write((_) {}, refreshExpired: true);

  ({Map<String, int> byStatus, Map<String, int> byChat}) get messageCounts {
    final counts = <String, int>{}, byChat = <String, int>{};
    final selected = _data['sources'] as Map;
    final invalid = selected.values.fold<int>(
      0,
      (sum, source) => sum + (source['invalid_records'] as int? ?? 0),
    );
    if (invalid > 0) counts['invalid_record'] = invalid;
    final cutoff = now()
        .subtract(const Duration(days: 30))
        .millisecondsSinceEpoch;
    for (final message in (_data['messages'] as Map).values) {
      if (!selected.containsKey(message['chat_id']) ||
          sourceAccessTime(message) <= cutoff) {
        continue;
      }
      final status = message['status'] as String;
      final chat = message['chat_id'] as String;
      counts[status] = (counts[status] ?? 0) + 1;
      byChat[chat] = (byChat[chat] ?? 0) + 1;
    }
    return (byStatus: counts, byChat: byChat);
  }

  Map<String, int> get statusCounts => messageCounts.byStatus;

  String get skippedSummary => skippedSummaryFor(statusCounts);

  String skippedSummaryFor(Map<String, int> counts) {
    const reasons = {
      'too_large': '正文超过16000字',
      'missing_body': '正文不可用',
      'unsupported_type': '非文本消息',
      'deleted': '消息已删除',
      'invalid_record': '消息记录格式异常',
    };
    return reasons.entries
        .where((entry) => (counts[entry.key] ?? 0) > 0)
        .map((entry) => '${counts[entry.key]} 条${entry.value}')
        .join('；');
  }

  List<Map<String, dynamic>> messages(String id) => (_data['messages'] as Map)
      .values
      .where(
        (m) =>
            m['chat_id'] == id &&
            sourceAccessTime(m) >
                now().subtract(const Duration(days: 30)).millisecondsSinceEpoch,
      )
      .map((m) => _copySourceMessage(m))
      .toList();

  /// Resolve only the referenced originals, rechecking access on every read.
  List<Map<String, dynamic>> messagesByEvidenceIds(Iterable<Object?> ids) {
    final cutoff = now()
        .subtract(const Duration(days: 30))
        .millisecondsSinceEpoch;
    final stored = _data['messages'] as Map;
    final selected = _data['sources'] as Map;
    final result = <Map<String, dynamic>>[];
    for (final id in ids.whereType<String>().toSet()) {
      final message = stored[id];
      if (message is Map<String, dynamic> &&
          message['evidence_id'] == id &&
          selected.containsKey(message['chat_id']) &&
          sourceAccessTime(message) > cutoff) {
        result.add(_copySourceMessage(message));
      }
    }
    return result;
  }

  /// Evidence ids of the stored messages with these Feishu message ids:
  /// another device's results cite Feishu by message id (space-source-sync
  /// §3.1). Access is checked when the originals are read.
  List<String> evidenceIdsByMessageIds(Iterable<Object?> messageIds) {
    final wanted = messageIds.whereType<String>().toSet();
    if (wanted.isEmpty) return const [];
    return [
      for (final message in (_data['messages'] as Map).values)
        if (message is Map &&
            wanted.contains(message['message_id']) &&
            message['evidence_id'] is String)
          message['evidence_id'] as String,
    ];
  }

  Future<void> grantProcessing(String provider, String purpose, bool enabled) =>
      _write((data) {
        if (provider.isEmpty ||
            purpose != 'profile' ||
            enabled && sources.isEmpty) {
          throw StateError('invalid_processing_grant');
        }
        final key = lifeFingerprint({'provider': provider, 'purpose': purpose});
        // Explicitly stopping processing survives restarts and source changes.
        // Older stores have no decision marker and use the product default.
        data['processing_disabled'] = !enabled;
        if (enabled) {
          data['grants'][key] = {'provider': provider, 'purpose': purpose};
        } else {
          data['grants'] = {};
        }
        data['processing_revision'] = (data['processing_revision'] as int) + 1;
      });

  /// Apply the default only to the configured model before starting a round.
  /// Validation within a running round never creates or renews permissions.
  Future<void> enableDefaultProcessing(String provider) => _write((data) {
    if (provider.isEmpty) throw StateError('invalid_processing_grant');
    if (data['processing_disabled'] == true ||
        (data['sources'] as Map).isEmpty ||
        defaultAllowed?.call() == false) {
      return;
    }
    final key = lifeFingerprint({'provider': provider, 'purpose': 'profile'});
    if ((data['grants'] as Map).containsKey(key)) return;
    data['grants'][key] = {'provider': provider, 'purpose': 'profile'};
    data['processing_revision'] = (data['processing_revision'] as int) + 1;
  });
  void validateProcessing(String provider, String purpose, int expected) {
    if (expected != processingRevision ||
        !_data['grants'].containsKey(
          lifeFingerprint({'provider': provider, 'purpose': purpose}),
        )) {
      throw StateError('processing_consent_required');
    }
  }

  List<Map<String, dynamic>> readAuthorizedEvidence(
    String provider,
    String purpose,
  ) {
    validateProcessing(provider, purpose, processingRevision);
    return _readSourceEvidence((
      data: _data,
      cutoff: now().subtract(const Duration(days: 30)).millisecondsSinceEpoch,
    ));
  }

  Future<List<Map<String, dynamic>>> readAuthorizedEvidenceAsync(
    String provider,
    String purpose,
  ) async {
    final expectedIdentity = identity,
        expectedGeneration = generation,
        expectedRevision = revision,
        consent = processingRevision;
    validateProcessing(provider, purpose, consent);
    final input = (
      data: _data,
      cutoff: now().subtract(const Duration(days: 30)).millisecondsSinceEpoch,
    );
    final rows = _largeSourceSnapshot(_data)
        ? await compute(_readSourceEvidence, input)
        : _readSourceEvidence(input);
    validateProcessing(provider, purpose, consent);
    if (_disposed ||
        identity != expectedIdentity ||
        generation != expectedGeneration ||
        revision != expectedRevision) {
      throw StateError('stale_inputs');
    }
    final cutoff = now()
        .subtract(const Duration(days: 30))
        .millisecondsSinceEpoch;
    return rows.where((message) => sourceAccessTime(message) > cutoff).toList();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
