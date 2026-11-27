import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'space_storage.dart';

Map<String, dynamic> _copy(Map value) =>
    Map<String, dynamic>.from(jsonDecode(jsonEncode(value)) as Map);

/// Only Host projections are authoritative. Pending edits are separate and are
/// retained through conflicts, process death, and transport retries.
/// Intent kind the Host accepts to resolve a projected executor approval.
const approvalResolveKind = 'approval.resolve';

class SpaceClientState extends ChangeNotifier {
  SpaceClientState(this.persistence);
  final SpacePersistence persistence;
  Map<String, dynamic> snapshot = {};

  /// Host device, epoch and relay URL the current connection is bound to. A
  /// `host_capabilities` value is only trusted while it was received under the
  /// same binding (docs/design/space-voice.md §8): any change hides it until
  /// the next snapshot.
  String? capabilityBinding;
  String? _snapshotBinding;

  /// Whether the Host advertised [capability] for this device under the
  /// current binding. It only shows or hides UI; the Host re-checks per call.
  /// Whether a snapshot has been received in this process; a reopened client
  /// has none until it asks, whatever snapshot it restored from disk.
  bool get snapshotBound => _snapshotBinding != null;

  bool hostCapability(String capability) =>
      capabilityBinding != null &&
      _snapshotBinding == capabilityBinding &&
      (snapshot['host_capabilities'] as List? ?? const []).contains(capability);
  final List<Map<String, dynamic>> pending = [];
  final Map<String, Map<String, dynamic>> previews = {};
  final List<Map<String, dynamic>> messages = [];

  /// Nova's opening of an empty main chat, kept on this phone only: the chat
  /// itself belongs to the Host. `before` names the message it precedes once
  /// the user has written one.
  Map<String, dynamic>? opening;
  Future<void> setOpening(Map<String, dynamic>? value) => transaction(() async {
    final previous = opening;
    opening = value;
    try {
      await save();
    } catch (_) {
      opening = previous;
      rethrow;
    } finally {
      changed();
    }
  });
  final Map<String, Map<String, dynamic>> chatRequests = {};
  final Map<String, Map<String, dynamic>> clientSources = {};
  final Map<String, Map<String, dynamic>> effects = {};
  final Set<String> completedOperations = {};

  /// Final receipts of awaited intents ([awaitedKind]) by op id, with the
  /// Host's `result` or error code. Kept in memory for the command that waits
  /// on one; such an intent never lingers in [pending] once it is settled.
  final Map<String, Map<String, dynamic>> awaitedReceipts = {};
  final Map<String, Map<String, dynamic>> chunks = {};
  int cursor = 0;
  bool hostOnline = false;
  bool waitingForApproval = false;
  String? error;

  /// Last time any channel (HTTP sync, live stream or a sent message) worked.
  DateTime? lastOkAt;
  int consecutiveFailures = 0;

  /// True while a manual reconnect is in flight, so the reconnect page can show progress.
  bool reconnecting = false;

  /// A working channel clears transient errors; fatal ones (version, pairing, keys, revoked) stay.
  void markOk([DateTime? now]) {
    lastOkAt = now ?? DateTime.now();
    consecutiveFailures = 0;
    if (error != null && !isFatalConnectionError(error!)) error = null;
  }

  void markFailure(String message) {
    error = message;
    consecutiveFailures++;
  }

  SpaceLinkStatus linkStatus([DateTime? now]) {
    final e = error;
    if (e == null) {
      return hostOnline ? SpaceLinkStatus.online : SpaceLinkStatus.hostOffline;
    }
    if (isFatalConnectionError(e)) return SpaceLinkStatus.blocked;
    final recent =
        lastOkAt != null &&
        (now ?? DateTime.now()).difference(lastOkAt!) <
            const Duration(seconds: 20);
    // One failing channel while another works is degraded, not disconnected.
    if (recent) {
      return hostOnline
          ? SpaceLinkStatus.degraded
          : SpaceLinkStatus.hostOffline;
    }
    if (consecutiveFailures >= 3) return SpaceLinkStatus.disconnected;
    return SpaceLinkStatus.connecting;
  }

  Future<void> _tail = Future.value();
  bool _disposed = false;
  void changed() {
    if (!_disposed) notifyListeners();
  }

  Future<T> transaction<T>(Future<T> Function() body) {
    final result = _tail.then((_) => body());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<void> open() async {
    final raw = await persistence.read();
    if (raw != null) {
      final value = jsonDecode(raw) as Map;
      snapshot = _copy(value['snapshot'] as Map? ?? {});
      pending.addAll(
        (value['pending'] as List? ?? []).map((v) => _copy(v as Map)),
      );
      // Manual profile corrections were removed. Every queued one goes, with
      // its text and sealed envelope, whatever its state; one that was
      // sealed may already have reached the Host, so only its id stays as a
      // receipt and it is never sent again. Operations depending on a
      // removed correction are rejected below.
      final corrections = <String>{};
      pending.removeWhere((p) {
        if (!_isProfileCorrection(p['kind'], p['input'])) return false;
        final id = p['op_id'];
        if (id is String) {
          corrections.add(id);
          if (p['envelope'] != null && p['status'] != 'rejected') {
            _legacyCorrectionReceipts.add(id);
          }
        }
        return true;
      });
      messages.addAll(
        (value['messages'] as List? ?? []).map((v) => _copy(v as Map)),
      );
      if (value['opening'] case final Map saved) opening = _copy(saved);
      clientSources.addAll(
        (value['client_sources'] as Map? ?? {}).map(
          (k, v) => MapEntry(k as String, _copy(v as Map)),
        ),
      );
      chatRequests.addAll(
        (value['chat_requests'] as Map? ?? {}).map(
          (k, v) => MapEntry(k as String, _copy(v as Map)),
        ),
      );
      for (final request in chatRequests.values) {
        if (['sending', 'sent'].contains(request['status'])) {
          request['status'] = 'unknown';
        }
      }
      for (final message in messages) {
        if (message['role'] == 'user' &&
            chatRequests[message['turn_id']]?['status'] == 'unknown') {
          message['status'] = 'unknown';
        }
      }
      effects.addAll(
        (value['effects'] as Map? ?? {}).map(
          (k, v) => MapEntry(k as String, _copy(v as Map)),
        ),
      );
      completedOperations
        ..addAll((value['completed'] as List? ?? []).cast<String>())
        ..addAll(_legacyCorrectionReceipts);
      _legacyCorrectionReceipts.clear();
      cursor = value['cursor'] as int? ?? 0;
      chunks.addAll(
        (value['chunks'] as Map? ?? {}).map(
          (k, v) => MapEntry(k as String, _copy(v as Map)),
        ),
      );
      // A process died after durable admission but before a durable receipt.
      // The system effect may already have happened; never repeat it.
      for (final entry in effects.values) {
        if (entry['status'] == 'executing') {
          entry.addAll({'status': 'unknown', 'error': 'interrupted_effect'});
        }
      }
      _rejectDependents({
        for (final p in pending)
          if (p['status'] == 'rejected') p['op_id'] as String,
      }, 'dependency_rejected');
      _rejectDependents(corrections, 'dependency_discarded');
      await save();
    }
    changed();
  }

  final _legacyCorrectionReceipts = <String>{};

  /// Intents whose caller waits for the Host's answer: schedule changes and
  /// profile edits. Their last receipts stay readable in [awaitedReceipts].
  static bool awaitedKind(Object? kind) =>
      '$kind'.startsWith('schedule.') ||
      const {
        'profile.suppress',
        'profile.about',
        'memory.forget',
      }.contains(kind);

  static bool _isProfileCorrection(Object? kind, Object? input) =>
      kind == 'source.input' && input is Map && input['kind'] == 'correction';

  Future<void> save() => persistence.write(
    jsonEncode({
      'v': 1,
      'snapshot': snapshot,
      'pending': pending,
      'messages': messages,
      'opening': ?opening,
      'chat_requests': chatRequests,
      'client_sources': clientSources,
      'effects': effects,
      'cursor': cursor,
      'completed': completedOperations.toList(),
      'chunks': chunks,
    }),
  );
  List<Map<String, dynamic>> cards(String collection) =>
      (snapshot[collection] as List? ?? [])
          .whereType<Map>()
          .map((v) => Map<String, dynamic>.from(v))
          .toList();

  /// Executor approvals the Host projects to its owner (`pending_approvals`).
  List<Map<String, dynamic>> get pendingApprovals => cards('pending_approvals');

  /// Queues an owner decision for a Host executor approval.
  Future<String> resolveApproval({
    required String conversationId,
    required String approvalId,
    required bool approved,
  }) => enqueue(approvalResolveKind, {
    'conversation_id': conversationId,
    'approval_id': approvalId,
    'approved': approved,
  });
  Future<String> enqueue(
    String kind,
    Map<String, dynamic> input, {
    String? tempId,
    List<String> dependsOn = const [],
    int? baseVersion,
    String? operationId,
    int? expiresAt,
  }) => transaction(() async {
    if (kind == 'chat.send' || kind == 'chat.cancel') {
      throw StateError('chat_is_online_only');
    }
    if (_isProfileCorrection(kind, input)) {
      throw StateError('profile_corrections_removed');
    }
    final id = operationId ?? newSpaceId();
    if (completedOperations.contains(id) ||
        pending.any((p) => p['op_id'] == id)) {
      return id;
    }
    pending.add({
      'v': 1,
      'type': 'intent',
      'op_id': id,
      'kind': kind,
      'input': _copy(input),
      'created_at': DateTime.now().millisecondsSinceEpoch,
      'expires_at': ?expiresAt,
      'temp_id': ?tempId,
      if (dependsOn.isNotEmpty) 'depends_on': dependsOn,
      'base_version': ?baseVersion,
      'status': 'pending',
    });
    await save();
    changed();
    return id;
  });
  Map<String, dynamic> wireIntent(Map<String, dynamic> intent) => {
    for (final key in [
      'v',
      'type',
      'op_id',
      'kind',
      'input',
      'created_at',
      'expires_at',
      'base_version',
      'temp_id',
      'depends_on',
    ])
      if (intent.containsKey(key)) key: intent[key],
  };
  Future<void> discard(String opId) => transaction(() async {
    // Dependent edits are retained for explicit user resolution too.
    pending.removeWhere((p) => p['op_id'] == opId);
    _rejectDependents({opId}, 'dependency_discarded');
    await save();
    changed();
  });

  /// Drops [opId] only if it was never sealed, in one step with the check, so
  /// "not sent" is true when this returns true. The controller attaches an
  /// envelope in a transaction too and sends only a row that is still queued.
  Future<bool> discardUnsent(String opId) => transaction(() async {
    final item = pending.where((p) => p['op_id'] == opId).firstOrNull;
    if (item == null || item['envelope'] != null) return false;
    pending.remove(item);
    await save();
    changed();
    return true;
  });
  void _rejectDependents(Set<String> failed, String error) {
    var changed = true;
    while (changed) {
      changed = false;
      for (final p in pending) {
        if (p['status'] == 'pending' &&
            (p['depends_on'] as List? ?? []).any(failed.contains)) {
          p.addAll({'status': 'rejected', 'error': error});
          if (p['kind'] == 'secret.put') {
            p['input'] = _copy(p['input'] as Map)..remove('value');
            p.remove('envelope');
          }
          failed.add(p['op_id'] as String);
          changed = true;
        }
      }
    }
  }

  Future<void> acceptHostVersion(String opId) => discard(opId);
  Future<String> collectSource({
    required String name,
    required String text,
    required String provider,
    required bool allowProcessing,
    String? sourceId,
  }) => transaction(() async {
    if (text.trim().isEmpty ||
        text.length > 16000 ||
        provider.isEmpty ||
        provider.length > 256) {
      throw StateError('invalid_source_input');
    }
    final id = sourceId ?? newSpaceId(),
        grantId = newSpaceId(),
        factId = newSpaceId();
    final previous = clientSources[id];
    final revision = (previous?['revision'] as int? ?? 0) + 1;
    final sourceVersion = (previous?['source_version'] as int? ?? 0) + 1;
    clientSources[id] = {
      'id': id,
      'name': name,
      'provider': provider,
      'revision': revision,
      'source_version': sourceVersion,
      'status': 'pending',
      'allow_processing': allowProcessing,
    };
    final now = DateTime.now().millisecondsSinceEpoch;
    pending.add({
      'v': 1,
      'type': 'intent',
      'op_id': grantId,
      'kind': 'source.input',
      'created_at': now,
      'status': 'pending',
      'input': {
        'kind': 'grant',
        'source_id': id,
        'revision': revision,
        'provider': provider,
        'allow_upload': true,
        'allow_processing': allowProcessing,
      },
    });
    pending.add({
      'v': 1,
      'type': 'intent',
      'op_id': factId,
      'kind': 'source.input',
      'created_at': now,
      'status': 'pending',
      'depends_on': [grantId],
      'input': {
        'kind': 'source_fact',
        'source_id': id,
        'grant_revision': revision,
        'resource_id': 'manual_$id',
        'source_version': '$sourceVersion',
        'text': text.trim(),
        'relation': 'self',
        'occurred_at': DateTime.now().toUtc().toIso8601String(),
      },
    });
    await save();
    changed();
    return id;
  });
  Future<void> revokeSource(String id, {bool delete = false}) =>
      transaction(() async {
        final source = clientSources[id];
        if (source == null) throw StateError('unknown_source');
        pending.removeWhere(
          (p) =>
              p['kind'] == 'source.input' &&
              (p['input'] as Map)['source_id'] == id &&
              p['envelope'] == null,
        );
        final revision = (source['revision'] as int) + 1, op = newSpaceId();
        source.addAll({
          'revision': revision,
          'status': delete ? 'deleting' : 'revoking',
          'allow_processing': false,
        });
        pending.add({
          'v': 1,
          'type': 'intent',
          'op_id': op,
          'kind': 'source.input',
          'created_at': DateTime.now().millisecondsSinceEpoch,
          'status': 'pending',
          'input': {
            'kind': 'grant',
            'source_id': id,
            'revision': revision,
            'provider': source['provider'],
            'allow_upload': false,
            'allow_processing': false,
          },
        });
        if (delete) {
          pending.add({
            'v': 1,
            'type': 'intent',
            'op_id': newSpaceId(),
            'kind': 'source.input',
            'created_at': DateTime.now().millisecondsSinceEpoch,
            'status': 'pending',
            'depends_on': [op],
            'input': {'kind': 'delete_source', 'source_id': id},
          });
        }
        await save();
        changed();
      });
  Future<void> beginChat(
    String id,
    String text,
    int now, {
    String conversationId = 'chat:main',
  }) => transaction(() async {
    chatRequests[id] = {'status': 'sending', 'created_at': now};
    messages.add({
      'id': 'user_$id',
      'turn_id': id,
      'role': 'user',
      'conversation_id': conversationId,
      'text': text,
      'created_at': now,
      'status': 'sending',
    });
    await save();
    changed();
  });
  Future<void> markChat(String id, String status, {String? error}) =>
      transaction(() async {
        final request = chatRequests[id];
        if (request == null) return;
        if (['sending', 'sent', 'unknown'].contains(request['status'])) {
          request.addAll({'status': status, 'error': ?error});
        }
        for (final message in messages) {
          if (message['role'] == 'user' && message['turn_id'] == id) {
            message['status'] = request['status'];
          }
        }
        await save();
        changed();
      });
  Future<void> apply(
    Map<String, dynamic> event, {
    int? sequence,
  }) => transaction(() async {
    if (event['v'] != 1) throw StateError('unsupported_business_version');
    switch (event['type']) {
      case 'snapshot.chunk':
        _chunk(event);
      case 'snapshot':
        _replaceSnapshot(_copy(event['snapshot'] as Map));
      case 'receipt':
        _receipt(event);
      case 'chat.delta':
        final id = event['op_id'] as String;
        if (!messages.any(
              (m) => m['turn_id'] == id && m['role'] == 'assistant',
            ) &&
            (event['sequence'] as int? ?? 0) >
                (previews[id]?['sequence'] as int? ?? -1)) {
          previews[id] = _copy(event);
        }
      case 'chat.final':
        final id = event['message_id'] as String;
        previews.remove(event['op_id']);
        chatRequests[event['op_id']]?.addAll({'status': event['status']});
        final item = {
          'id': id,
          'turn_id': event['op_id'],
          'conversation_id': event['conversation_id'],
          'role': 'assistant',
          'text': event['text'],
          'status': event['status'],
          if (event['error'] != null) 'error': event['error'],
        };
        final existing = messages.indexWhere((m) => m['id'] == id);
        if (existing < 0) {
          messages.add(item);
        } else {
          // The script belongs to the text it was written for: a final with the
          // same text keeps it, and an edited text drops it.
          final voice = messages[existing]['voice'];
          if (voice is Map && messages[existing]['text'] == item['text']) {
            item['voice'] = voice;
          }
          messages[existing] = item;
        }
      case 'notification':
        final cards = this.cards('notifications');
        cards.removeWhere((c) => c['id'] == event['id']);
        cards.add(_copy(event));
        snapshot['notifications'] = cards;
      default:
        // Additive unknown business events are safe to skip after authentication.
        break;
    }
    if (sequence != null && sequence > cursor) cursor = sequence;
    await save();
    changed();
  });
  void _chunk(Map<String, dynamic> event) {
    final id = event['snapshot_id'] as String;
    final index = event['index'] as int, total = event['total'] as int;
    final data = event['data'] as String;
    if (total < 1 ||
        total > 512 ||
        index < 0 ||
        index >= total ||
        utf8.encode(data).length > 96 * 1024) {
      throw StateError('invalid_snapshot_chunk');
    }
    if (!chunks.containsKey(id) && chunks.length >= 2) {
      chunks.remove(chunks.keys.first);
    }
    final group = chunks.putIfAbsent(
      id,
      () => {'total': total, 'parts': <String, dynamic>{}, 'bytes': 0},
    );
    if (group['total'] != total) throw StateError('snapshot_chunk_mismatch');
    final parts = group['parts'] as Map;
    if (parts.containsKey('$index') && parts['$index'] != data) {
      throw StateError('snapshot_chunk_conflict');
    }
    final bytes =
        (group['bytes'] as int? ??
            parts.values.fold<int>(
              0,
              (n, v) => n + utf8.encode(v as String).length,
            )) +
        (parts.containsKey('$index') ? 0 : utf8.encode(data).length);
    if (bytes > 16 * 1024 * 1024) throw StateError('snapshot_too_large');
    group['bytes'] = bytes;
    parts['$index'] = data;
    if (parts.length == total) {
      final serialized = List.generate(
        total,
        (i) => parts['$i'] as String,
      ).join();
      if (utf8.encode(serialized).length > 16 * 1024 * 1024) {
        throw StateError('snapshot_too_large');
      }
      _replaceSnapshot(_copy(jsonDecode(serialized) as Map));
      chunks.remove(id);
    }
  }

  void _replaceSnapshot(Map<String, dynamic> value) {
    if (value['schema_version'] != 1) {
      throw StateError('unsupported_display_version');
    }
    if ((value['revision'] as int? ?? 0) <
        (snapshot['revision'] as int? ?? 0)) {
      return;
    }
    final processing = value['source_processing'];
    _snapshotBinding = capabilityBinding;
    snapshot = {
      for (final key in [
        'schema_version',
        'revision',
        'goals',
        'todos',
        'ideas',
        'profile',
        'profile_presentation',
        'profile_remark',
        'timeline_entries',
        'timeline_opening',
        'timeline_available_evidence_ids',
        'conversations',
        'schedules',
        'capabilities',
        'timeline',
        'diaries',
        'feed',
        'notifications',
        'chat',
        'processing_provider',
        'owner',
        'host_settings',
        'host_credentials',
        'host_feishu',
        'pending_approvals',
        'host_capabilities',
      ])
        if (value.containsKey(key)) key: value[key],
      if (processing is Map)
        'source_processing': {
          'status':
              const [
                'idle',
                'working',
                'ready',
                'failed',
              ].contains(processing['status'])
              ? processing['status']
              : 'idle',
          'needs_update': processing['needs_update'] == true,
        },
    };
    for (final raw in (value['chat'] as List? ?? []).whereType<Map>()) {
      final item = _copy(raw);
      final index = messages.indexWhere(
        (m) =>
            m['id'] == item['id'] ||
            (item['turn_id'] != null &&
                m['turn_id'] == item['turn_id'] &&
                m['role'] == item['role']),
      );
      if (index < 0) {
        messages.add(item);
      } else {
        messages[index] = item;
      }
      if (item['role'] == 'assistant') previews.remove(item['turn_id']);
    }
  }

  void _receipt(Map<String, dynamic> event) {
    final opId = event['op_id'];
    final chatRequest = chatRequests[opId];
    if (chatRequest != null) {
      chatRequest.addAll({
        'status': event['status'] == 'accepted'
            ? 'accepted'
            : event['status'] == 'pending'
            ? 'sent'
            : 'failed',
        'error': event['error'],
      });
      for (final message in messages) {
        if (message['turn_id'] == opId && message['role'] == 'user') {
          message.addAll({
            'status': chatRequest['status'],
            'error': event['error'],
          });
        }
      }
    }
    final item = pending.where((p) => p['op_id'] == opId).firstOrNull;
    if (event['snapshot'] is Map) {
      _replaceSnapshot(_copy(event['snapshot'] as Map));
    }
    if (item == null) return;
    if (item['kind'] == 'source.input') {
      final input = item['input'] as Map;
      final source = clientSources[input['source_id']];
      if (source != null) {
        if (event['status'] == 'accepted') {
          if (input['kind'] == 'source_fact') source['status'] = 'accepted';
          if (input['kind'] == 'grant' && input['allow_upload'] == false) {
            source['status'] = 'revoked';
          }
          if (input['kind'] == 'delete_source') source['status'] = 'deleted';
        } else if (event['status'] == 'conflict' ||
            event['status'] == 'rejected') {
          source['status'] = event['status'];
          source['error'] = event['error'];
        }
      }
    }
    if (awaitedKind(item['kind']) && event['status'] != 'pending') {
      awaitedReceipts.remove(opId);
      awaitedReceipts[opId as String] = {
        'status': event['status'],
        'result': ?event['result'],
        'error': ?event['error'],
      };
      if (awaitedReceipts.length > 32) {
        awaitedReceipts.remove(awaitedReceipts.keys.first);
      }
    }
    if (event['status'] == 'accepted') {
      completedOperations.add(opId as String);
      pending.remove(item);
      final remaps = event['id_map'] as Map? ?? {};
      for (final p in pending) {
        // Sent wire bodies are immutable. Host also performs dependency remap.
        if (p['envelope'] == null) {
          p['input'] = _remap(_copy(p['input'] as Map), remaps);
        }
      }
    } else if (awaitedKind(item['kind']) &&
        (event['status'] == 'conflict' || event['status'] == 'rejected')) {
      // The waiting command reports the refusal; nothing is left to resolve.
      pending.remove(item);
    } else if (event['status'] == 'conflict' || event['status'] == 'rejected') {
      item['status'] = event['status'];
      item['error'] = event['error'];
      if (event['status'] == 'rejected') {
        _rejectDependents({opId as String}, 'dependency_rejected');
      }
      // A refused key is never resent, so the phone keeps neither its plaintext nor its envelope.
      if (item['kind'] == 'secret.put') {
        item['input'] = _copy(item['input'] as Map)..remove('value');
        item.remove('envelope');
      }
    }
  }

  Map<String, dynamic> _remap(Map<String, dynamic> input, Map remaps) {
    for (final key in ['id', 'goal_id', 'idea_id']) {
      if (remaps.containsKey(input[key])) input[key] = remaps[input[key]];
    }
    return input;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

enum SpaceLinkStatus {
  connecting,
  online,
  degraded,
  hostOffline,
  disconnected,
  blocked,
}

/// Errors that need the user or an update; they are never cleared by an unrelated successful channel.
bool isFatalConnectionError(String error) =>
    error.contains('incompatible_business_version') ||
    error.contains('unsupported_display_version') ||
    error.contains('unknown_device') ||
    error.contains('inactive') ||
    error.contains('waiting_for_host_key') ||
    error.contains('missing_content_key') ||
    error.contains('revoked') ||
    error.contains('needs_repair');
