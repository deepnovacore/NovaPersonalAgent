import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../conversation/local_conversation_store.dart';
import '../conversation/proactive_envelope.dart';
import '../ledger/replay.dart' show Json;
import 'op_log.dart';

// 14-conversation-sync-spec.md §2: the `conversations` log over the phone's
// conversation store. The store stays the state; the model only remembers
// which messages are synced and what the hub holds for each.

const toolTextLimit = 16000;
const mainConversation = 'chat:main';

/// Longest session or message id either end accepts (14 §2.2).
const maxIdLength = 128;

/// Cuts to [limit] code points, as the desktop does (14 §2.1).
String clipPoints(String text, int limit) {
  if (text.length <= limit) return text;
  final runes = text.runes;
  return runes.length > limit ? String.fromCharCodes(runes.take(limit)) : text;
}

bool _id(Object? id) =>
    id is String && id.isNotEmpty && id.length <= maxIdLength;

/// The synced form of a phone message, or null for one that stays on this
/// device (14 §2.1).
Json? syncedMessage(Map message) {
  if (message['nova_welcome'] == true) return null;
  if (message['role'] == 'user' && message['voice_transcript_final'] == false) {
    return null;
  }
  final id = message['id'];
  if (id is! String) return null;
  final role = message['role'] as String;
  String clip(String text) =>
      role == 'tool' ? clipPoints(text, toolTextLimit) : text;
  final calls = message['tool_calls'];
  return {
    'id': id,
    'role': role,
    'text': clip(message['content'] as String),
    'at': message['time'],
    if (calls is List && calls.isNotEmpty)
      'tool_calls': [
        for (final c in calls.whereType<Map>())
          {
            'id': c['id'],
            'name': (c['function'] as Map?)?['name'] ?? '',
            'arguments': () {
              final a = (c['function'] as Map?)?['arguments'];
              final text = a is String ? a : jsonEncode(a ?? {});
              return clipPoints(text, toolTextLimit);
            }(),
          },
      ],
    if (message['tool_call_id'] is String)
      'tool_call_id': message['tool_call_id'],
    if (message['interrupted'] == true) 'interrupted': true,
    if (message['voice_item'] != null) 'voice': true,
    if (message['feedback'] is String) 'feedback': message['feedback'],
    // The report a bubble in the persona's voice was said from: follow-up
    // questions on the other device read it too.
    if (message['nova_report'] is String)
      'report': clipPoints(message['nova_report'] as String, 6000),
    if (validProactiveEnvelope(message['proactive']))
      'proactive': message['proactive'],
  };
}

/// A phone message from its synced form.
Json localMessage(Map synced) => {
  'id': synced['id'],
  'role': synced['role'],
  'content': synced['text'],
  'time': synced['at'],
  if (synced['tool_calls'] is List)
    'tool_calls': [
      for (final c in (synced['tool_calls'] as List).cast<Map>())
        {
          'id': c['id'],
          'type': 'function',
          'function': {'name': c['name'], 'arguments': c['arguments']},
        },
    ],
  if (synced['tool_call_id'] is String) 'tool_call_id': synced['tool_call_id'],
  if (synced['interrupted'] == true) 'interrupted': true,
  if (synced['feedback'] is String) 'feedback': synced['feedback'],
  if (synced['report'] is String && (synced['report'] as String).isNotEmpty)
    'nova_report': clipPoints(synced['report'] as String, 6000),
  if (validProactiveEnvelope(synced['proactive']))
    'proactive': synced['proactive'],
};

String _hash(String text) =>
    sha256.convert(utf8.encode(text)).toString().substring(0, 16);

/// What the model remembers of one message: `[text hash, interrupted,
/// feedback, confirmed]`.
List _record(Json synced, {required bool confirmed}) => [
  _hash(synced['text'] as String),
  synced['interrupted'] == true,
  synced['feedback'],
  confirmed,
];

bool _validMessage(Object? m) {
  if (m is! Map) return false;
  final calls = m['tool_calls'];
  return _id(m['id']) &&
      ['user', 'assistant', 'tool'].contains(m['role']) &&
      m['text'] is String &&
      m['at'] is String &&
      (calls == null ||
          calls is List &&
              calls.every(
                (c) =>
                    c is Map &&
                    c['id'] is String &&
                    c['name'] is String &&
                    c['arguments'] is String,
              )) &&
      (m['tool_call_id'] == null || m['tool_call_id'] is String) &&
      (m['report'] == null || m['report'] is String) &&
      (m['feedback'] == null || m['feedback'] is String);
}

bool validConversationOp(Json op) {
  if (!_id(op['session'])) return false;
  return switch (op['type']) {
    'session.create' => op['title'] == null || op['title'] is String,
    'session.rename' => op['title'] is String,
    'session.delete' => true,
    'message.append' => _validMessage(op['message']),
    'message.more' => _id(op['message']) && op['text'] is String,
    // Feedback is null or a string; any other value refuses the whole mark, as
    // on the desktop.
    'message.mark' =>
      _id(op['message']) &&
          op['set'] is Map &&
          (op['set'] as Map).keys.every(
            (k) => const [
              'text',
              'interrupted',
              'feedback',
              'removed',
            ].contains(k),
          ) &&
          (!(op['set'] as Map).containsKey('feedback') ||
              op['set']['feedback'] == null ||
              op['set']['feedback'] is String),
    _ => false,
  };
}

class ConversationSyncModel implements LogModel {
  ConversationSyncModel(this.store, {Json? state, this.opBudget = 40000})
    : _state =
          state ?? {'sessions': <String, dynamic>{}, 'deleted': <dynamic>[]};

  final ConversationStore store;

  /// Largest op as UTF-8 JSON (OpLogOptions.opBudget).
  final int opBudget;
  final Json _state;

  @override
  Json get state => _state;

  Map get _sessions => _state['sessions'] as Map;
  List get _deleted => _state['deleted'] as List;

  Map _session(String id) =>
      _sessions.putIfAbsent(
            id,
            () => <String, dynamic>{'title': null, 'm': <String, dynamic>{}},
          )
          as Map;

  @override
  bool valid(Json op) => validConversationOp(op);

  @override
  bool erases(Json op) =>
      op['type'] == 'session.delete' ||
      op['type'] == 'message.mark' && (op['set'] as Map)['removed'] == true;

  // ---- send (14 §2.4) ----

  @override
  Future<List<Json>> changes() async {
    final ops = <Json>[];
    final rows = store.conversations;
    final live = <String>{};
    for (final row in rows) {
      final id = row['id'] as String;
      if (_deleted.contains(id)) continue;
      live.add(id);
      final title = row['title'] is String && id != mainConversation
          ? row['title'] as String
          : null;
      if (!_sessions.containsKey(id)) {
        ops.add({'type': 'session.create', 'session': id, 'title': title});
        _session(id)['title'] = title;
      } else if (title != null && title != _session(id)['title']) {
        ops.add({'type': 'session.rename', 'session': id, 'title': title});
        _session(id)['title'] = title;
      }
      final known = _session(id)['m'] as Map;
      final seen = <String>{};
      final active = row['active_turn'] != null;
      for (final message in row['messages'] as List) {
        final synced = syncedMessage(message as Map);
        if (synced == null) continue;
        final mid = synced['id'] as String;
        seen.add(mid);
        final record = known[mid] as List?;
        if (record == null) {
          if (active) continue;
          ops.addAll(_append(id, synced));
          known[mid] = _record(synced, confirmed: false);
          continue;
        }
        final set = <String, dynamic>{
          if (_hash(synced['text'] as String) != record[0])
            'text': synced['text'],
          if ((synced['interrupted'] == true) != record[1])
            'interrupted': synced['interrupted'] == true,
          if (synced['feedback'] != record[2]) 'feedback': synced['feedback'],
        };
        if (set.isNotEmpty) {
          ops.addAll(_mark(id, mid, set));
          known[mid] = _record(synced, confirmed: record[3] == true);
        }
      }
      if (active) continue;
      for (final mid in known.keys.where((k) => !seen.contains(k)).toList()) {
        ops.add({
          'type': 'message.mark',
          'session': id,
          'message': mid,
          'set': {'removed': true},
        });
        known.remove(mid);
      }
    }
    for (final id
        in _sessions.keys
            .where((k) => !live.contains(k) && k != mainConversation)
            .toList()) {
      ops.add({'type': 'session.delete', 'session': id});
      _sessions.remove(id);
      _deleted.add(id);
    }
    return ops;
  }

  /// `message.append`, with `message.more` for text past one record
  /// (14 §2.2).
  List<Json> _append(String session, Json synced) {
    final op = {
      'type': 'message.append',
      'session': session,
      'message': synced,
    };
    if (utf8.encode(jsonEncode(op)).length <= opBudget) return [op];
    final text = synced['text'] as String;
    final head = {...synced, 'text': ''};
    final room = opBudget - utf8.encode(jsonEncode(head)).length - 512;
    final pieces = cutText(
      text,
      (p) => utf8.encode(jsonEncode(p)).length <= room,
    );
    return [
      {
        'type': 'message.append',
        'session': session,
        'message': {...synced, 'text': pieces.first},
      },
      for (final p in pieces.skip(1))
        {
          'type': 'message.more',
          'session': session,
          'message': synced['id'],
          'text': p,
        },
    ];
  }

  /// `message.mark`, with `message.more` for a new text past one record.
  List<Json> _mark(String session, String mid, Json set) {
    final op = {
      'type': 'message.mark',
      'session': session,
      'message': mid,
      'set': set,
    };
    if (utf8.encode(jsonEncode(op)).length <= opBudget) return [op];
    final room =
        opBudget -
        utf8
            .encode(
              jsonEncode({
                ...op,
                'set': {...set, 'text': ''},
              }),
            )
            .length -
        512;
    final pieces = cutText(
      set['text'] as String,
      (p) => utf8.encode(jsonEncode(p)).length <= room,
    );
    return [
      {
        ...op,
        'set': {...set, 'text': pieces.first},
      },
      for (final p in pieces.skip(1))
        {'type': 'message.more', 'session': session, 'message': mid, 'text': p},
    ];
  }

  // ---- receive ----

  bool _anchored(Map message, Map known) {
    final synced = syncedMessage(message);
    if (synced == null) return true;
    final record = known[synced['id']] as List?;
    return record != null && record[3] == true;
  }

  /// 14 §2.3: tool results follow their call; anything else goes after the
  /// last confirmed (or never synced) message, before this device's
  /// unconfirmed ones.
  int _place(List messages, Map known, Map message) {
    final call = message['tool_call_id'];
    if (message['role'] == 'tool' && call is String) {
      final at = messages.indexWhere(
        (m) =>
            m['role'] == 'assistant' &&
            (m['tool_calls'] as List? ?? const []).any(
              (c) => c is Map && c['id'] == call,
            ),
      );
      if (at >= 0) {
        var i = at + 1;
        while (i < messages.length &&
            messages[i]['role'] == 'tool' &&
            _anchored(messages[i] as Map, known)) {
          i += 1;
        }
        return i;
      }
    }
    for (var i = messages.length - 1; i >= 0; i--) {
      if (_anchored(messages[i] as Map, known)) return i + 1;
    }
    return 0;
  }

  Map<String, dynamic> _row(List<Map<String, dynamic>> rows, String id) {
    for (final row in rows) {
      if (row['id'] == id) return row;
    }
    final row = <String, dynamic>{
      'id': id,
      'backend': 'local',
      'messages': <dynamic>[],
    };
    rows.add(row);
    return row;
  }

  /// The store edit is all or nothing; so is the model's state with it.
  Future<void> _edit(
    void Function(List<Map<String, dynamic>> rows) change,
  ) async {
    final saved = jsonDecode(jsonEncode(_state)) as Map;
    try {
      await store.syncEdit(change);
    } catch (_) {
      _state
        ..clear()
        ..addAll(Map<String, dynamic>.from(saved));
      rethrow;
    }
  }

  @override
  Future<void> apply(List<LoggedOp> ops) => _edit((rows) {
    for (final o in ops) {
      _applyOne(rows, o.op, own: o.own);
    }
  });

  void _applyOne(
    List<Map<String, dynamic>> rows,
    Json op, {
    required bool own,
  }) {
    final id = op['session'] as String;
    if (_deleted.contains(id)) return;
    switch (op['type']) {
      case 'session.create':
        final known = _sessions.containsKey(id);
        final row = _row(rows, id);
        final title = op['title'] as String?;
        if (!known) {
          _session(id)['title'] = title;
          if (title != null && row['title'] == null) row['title'] = title;
        }
      case 'session.rename':
        final row = rows.where((r) => r['id'] == id).firstOrNull;
        if (row == null || id == mainConversation) return;
        final session = _session(id);
        // A local rename not sent yet is sent next and wins.
        if (row['title'] == session['title'] || row['title'] == null) {
          row['title'] = op['title'];
        }
        session['title'] = op['title'];
      case 'session.delete':
        if (id == mainConversation) return;
        rows.removeWhere((r) => r['id'] == id);
        _sessions.remove(id);
        _deleted.add(id);
      case 'message.append':
        final synced = Map<String, dynamic>.from(op['message'] as Map);
        final row = _row(rows, id);
        if (!_sessions.containsKey(id)) _session(id);
        final known = _session(id)['m'] as Map;
        final messages = row['messages'] as List;
        final mid = synced['id'] as String;
        final at = messages.indexWhere((m) => m['id'] == mid);
        if (at >= 0) {
          final record = known[mid] as List?;
          if (record == null || record[3] == true) return;
          record[3] = true;
          // Read back: move to its place in hub order.
          final message = messages.removeAt(at);
          messages.insert(_place(messages, known, message as Map), message);
          return;
        }
        // Removed here and not sent yet, or own and since removed.
        if (known.containsKey(mid) || own) return;
        final message = localMessage(synced);
        known[mid] = _record(synced, confirmed: true);
        messages.insert(_place(messages, known, message), message);
      case 'message.more':
        // Never creates a session: an orphan op is dropped.
        final session = _sessions[id] as Map?;
        if (session == null || own) return;
        final row = rows.where((r) => r['id'] == id).firstOrNull;
        final mid = op['message'] as String;
        final message = (row?['messages'] as List?)
            ?.where((m) => m['id'] == mid)
            .firstOrNull;
        final record = (session['m'] as Map)[mid] as List?;
        if (message == null || record == null) return;
        // A local edit not sent yet is sent next and wins.
        if (_hash(message['content'] as String) != record[0]) return;
        message['content'] = '${message['content']}${op['text']}';
        record[0] = _hash(message['content'] as String);
      case 'message.mark':
        // Own marks are already in place; an orphan mark is dropped.
        final session = _sessions[id] as Map?;
        if (session == null || own) return;
        final row = rows.where((r) => r['id'] == id).firstOrNull;
        final known = session['m'] as Map;
        final mid = op['message'] as String;
        final messages = row?['messages'] as List?;
        final message = messages?.where((m) => m['id'] == mid).firstOrNull;
        final record = known[mid] as List?;
        final set = op['set'] as Map;
        if (set['removed'] == true) {
          messages?.removeWhere((m) => m['id'] == mid);
          known.remove(mid);
          return;
        }
        if (message == null || record == null) return;
        final current = syncedMessage(message as Map);
        if (set['text'] is String) {
          // Local edits not sent yet are sent next and win.
          if (current != null &&
              _hash(current['text'] as String) == record[0]) {
            message['content'] = set['text'];
          }
          record[0] = _hash(set['text'] as String);
        }
        if (set['interrupted'] is bool) {
          if ((message['interrupted'] == true) == record[1]) {
            message['interrupted'] = set['interrupted'];
          }
          record[1] = set['interrupted'];
        }
        // Feedback is a word or nothing; anything else is not applied.
        if (set.containsKey('feedback') &&
            (set['feedback'] == null || set['feedback'] is String)) {
          if (message['feedback'] == record[2]) {
            if (set['feedback'] == null) {
              message.remove('feedback');
            } else {
              message['feedback'] = set['feedback'];
            }
          }
          record[2] = set['feedback'];
        }
    }
  }

  // ---- snapshots (14 §6) ----

  @override
  Json snapshot() => {
    'sessions': [
      for (final row in store.conversations)
        if (_sessions.containsKey(row['id']))
          {
            'id': row['id'],
            'title': (_sessions[row['id']] as Map)['title'],
            'messages': [
              for (final m in row['messages'] as List)
                if (syncedMessage(m as Map) case final synced?)
                  if (((_session(row['id'] as String)['m'] as Map)[synced['id']]
                          as List?)?[3] ==
                      true)
                    synced,
            ],
          },
    ],
    'deleted': [..._deleted],
  };

  @override
  Future<void> restore(Json snapshot) => _edit((rows) {
    final deleted = (snapshot['deleted'] as List? ?? const []).cast<String>();
    for (final id in deleted) {
      rows.removeWhere((r) => r['id'] == id);
      _sessions.remove(id);
      if (!_deleted.contains(id)) _deleted.add(id);
    }
    for (final s in (snapshot['sessions'] as List? ?? const []).cast<Map>()) {
      final id = s['id'];
      if (id is! String || _deleted.contains(id)) continue;
      final row = _row(rows, id);
      final session = _session(id);
      final title = s['title'] as String?;
      if (row['title'] == null || row['title'] == session['title']) {
        if (title != null) row['title'] = title;
      }
      session['title'] = title;
      final known = session['m'] as Map;
      final incoming = [
        for (final m in (s['messages'] as List? ?? const []))
          if (_validMessage(m)) Map<String, dynamic>.from(m as Map),
      ];
      final ids = {for (final m in incoming) m['id']};
      final messages = row['messages'] as List;
      final byId = {
        for (final m in messages)
          if (m['id'] is String) m['id']: m,
      };
      final lead = <dynamic>[], rest = <dynamic>[];
      var past = false;
      for (final m in messages) {
        final synced = syncedMessage(m as Map);
        if (synced != null) past = true;
        if (synced != null && ids.contains(synced['id'])) continue;
        final record = synced == null ? null : known[synced['id']] as List?;
        // Confirmed here but gone from the formal state: removed.
        if (record != null && record[3] == true) {
          known.remove(synced!['id']);
          continue;
        }
        (past ? rest : lead).add(m);
      }
      final formal = <dynamic>[];
      for (final synced in incoming) {
        final local = byId[synced['id']];
        final message = local ?? localMessage(synced);
        final record = known[synced['id']] as List?;
        final mine = local == null ? null : syncedMessage(local as Map);
        // Local edits not sent yet are sent next and win.
        if (mine != null && record != null) {
          if (_hash(mine['text'] as String) == record[0]) {
            message['content'] = synced['text'];
          }
          if ((mine['interrupted'] == true) == record[1] &&
              synced['interrupted'] == true) {
            message['interrupted'] = true;
          }
          // As a mark: feedback missing from the formal state was cleared.
          if (mine['feedback'] == record[2]) {
            if (synced['feedback'] is String) {
              message['feedback'] = synced['feedback'];
            } else {
              message.remove('feedback');
            }
          }
        } else if (local != null) {
          message['content'] = synced['text'];
          if (synced['interrupted'] == true) message['interrupted'] = true;
          if (synced['feedback'] is String) {
            message['feedback'] = synced['feedback'];
          }
        }
        known[synced['id']] = _record(synced, confirmed: true);
        formal.add(message);
      }
      row['messages'] = [...lead, ...formal, ...rest];
    }
  });
}
