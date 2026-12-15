import 'dart:convert';
import 'dart:io';

import '../agent_core/scheduled_agent_runner.dart';
import '../sync/space_task_runner.dart' show FileDeliveredTasks;
import 'local_conversation_store.dart';
import 'proactive_envelope.dart';
import '../telemetry/telemetry.dart';

/// Writes a proactive message into [conversation] once per [id]; a message
/// already there (it may have come through the conversation sync) is kept.
Future<void> deliverProactive(
  ConversationStore store, {
  required String id,
  required String text,
  required Map envelope,
  String conversation = ConversationStore.mainId,
  String? report,
}) async {
  if (conversation == ConversationStore.mainId) await store.ensureMain();
  final row = store.conversations
      .where((c) => c['id'] == conversation)
      .firstOrNull;
  if (row == null) return;
  final messages = row['messages'] as List? ?? const [];
  if (messages.any((m) => m is Map && m['id'] == id)) return;
  await store.append(conversation, {
    'id': id,
    'role': 'assistant',
    'content': text,
    'proactive': envelope,
    // The full answer behind a reworded bubble, for follow-up questions.
    if (report != null && report != text) 'nova_report': report,
  }, external: true);
  Telemetry.instance.count('usage', {'group': 'proactive', 'key': 'delivered'});
}

/// On first use, runs that ended within this window are still imported: a
/// result the background engine settled just before the app first opened
/// the inbox (and whose notice may point at it) is not history.
const firstSyncRecentWindow = Duration(hours: 24);

/// Turns the runs this phone settled into main-conversation messages. Only
/// the app's engine uses it: the background engine never opens the
/// conversation store.
class ScheduledResultsInbox {
  ScheduledResultsInbox(this.file, {DateTime Function()? now, this.voice})
    : _now = now ?? DateTime.now;

  /// Says a run's answer in the persona's voice for the bubble; given the
  /// title, answer, goal, the main conversation's last turns and whether the
  /// run read the user's connected messages (whose grants then decide which
  /// model may voice it). Null (or a null result) posts the answer as before.
  final Future<String?> Function(
    String title,
    String answer,
    String? goal,
    List<(String, String)> recent,
    bool readsMessages,
  )?
  voice;

  /// `proactive-delivered-v1.json` in the Space's directory.
  final File file;
  final DateTime Function() _now;
  final _delivered = FileDeliveredTasks();
  Future<void> _tail = Future.value();

  /// [runs] are the scheduler's runs; [result] reads a run's stored answer,
  /// null when none is stored.
  Future<void> sync(
    ConversationStore store,
    List<Map<String, dynamic>> runs,
    Future<String?> Function(String runId) result,
  ) => _tail = _tail
      .catchError((Object _) {})
      .then((_) => _sync(store, runs, result));

  /// Whether a run ended within [firstSyncRecentWindow]. Runs carry no end
  /// time; `claimed_at` precedes the end, so a run claimed within the window
  /// also ended within it. A run without it counts as history.
  bool _recent(Map run) {
    final claimed = DateTime.tryParse('${run['claimed_at']}');
    return claimed != null &&
        _now().difference(claimed) <= firstSyncRecentWindow;
  }

  Future<void> _sync(
    ConversationStore store,
    List<Map<String, dynamic>> all,
    Future<String?> Function(String runId) result,
  ) async {
    if (!file.existsSync()) {
      // The first time, what ended long ago is only learned: old results do
      // not flood the conversation. They are recorded in one write before
      // anything is imported, so an interrupted first pass leaves none of
      // them to the next.
      final history = {
        for (final run in all)
          if (_messageId(run) case final id? when !_recent(run)) id,
      };
      File('${file.path}.tmp')
        ..writeAsStringSync(jsonEncode(history.toList()))
        ..renameSync(file.path);
    }
    _delivered.open(file);
    for (final run in all) {
      final id = _messageId(run);
      if (id == null || _delivered.has(id)) continue;
      // A run that cannot be told is recorded and skipped, so it does not
      // hold back the runs after it on every pass. A failed write is not
      // recorded: the next pass tries again.
      final (String, Map, String?) message;
      try {
        message = await _message(
          run,
          run['run_id'],
          run['status'],
          result,
          store,
        );
      } catch (_) {
        _delivered.add(id);
        continue;
      }
      await deliverProactive(
        store,
        id: id,
        text: message.$1,
        envelope: message.$2,
        report: message.$3,
      );
      _delivered.add(id);
    }
  }

  /// The main conversation's last turns, oldest first.
  static List<(String, String)> _recentTurns(ConversationStore store) {
    final main = store.conversations
        .where((c) => c['id'] == ConversationStore.mainId)
        .firstOrNull;
    final messages = main?['messages'] as List? ?? const [];
    return [
      for (final m in messages)
        if (m is Map &&
            (m['role'] == 'user' || m['role'] == 'assistant') &&
            m['content'] is String &&
            (m['content'] as String).trim().isNotEmpty)
          (m['role'] as String, m['content'] as String),
    ].reversed.take(6).toList().reversed.toList();
  }

  /// The id of [run]'s message, null when this phone writes none for it: a
  /// run another device settled reaches it through the conversation sync.
  String? _messageId(Map run) {
    final runId = run['run_id'], status = run['status'];
    if (runId is! String || status is! String) return null;
    // 「立即执行」 was asked for on its page, where its result shows.
    if (scheduleRunManual(run)) return null;
    if (!scheduleRunMessaged(status)) return null;
    return scheduleMessageId(runId, status);
  }

  /// The text and envelope of [run]'s message.
  Future<(String, Map, String?)> _message(
    Map run,
    String runId,
    String status,
    Future<String?> Function(String runId) result,
    ConversationStore store,
  ) async {
    final definition = run['definition'] as Map;
    final name = scheduleRunName(definition);
    // A missing or unreadable result is told as an unknown outcome.
    var outcome = status;
    String? answer;
    if (status == 'completed') {
      try {
        answer = await result(runId);
      } catch (_) {}
      if (answer == null) outcome = 'outcome_unknown';
    }
    final String text;
    if (answer != null) {
      String? voiced;
      if (voice case final say?) {
        try {
          voiced = await say(
            name,
            answer,
            definition['goal'] as String?,
            _recentTurns(store),
            (definition['context'] as Map?)?['messages'] == true,
          );
        } catch (_) {}
      }
      text = voiced ?? '$name\n$answer';
    } else {
      text = scheduleOutcomeMessage(
        definition,
        outcome,
        // A completed run whose answer is gone has no reason of its own.
        // Only the code's words: this message syncs and reaches the model,
        // so the stored detail (a provider's or an exception's text) stays
        // on the run's page.
        reason: status == outcome ? run['reason'] : null,
        tookOver: run['took_over'] == true,
      );
    }
    final envelope = {
      'v': 1,
      'kind': answer != null ? 'task_result' : 'task_outcome',
      'source': {
        'type': 'schedule',
        'id': run['schedule_id'],
        'title': name.length > 120 ? name.substring(0, 120) : name,
      },
      'admission': 'exempt',
      'urgency': 'normal',
    };
    // A run without its schedule id, say, makes no valid message.
    if (!validProactiveEnvelope(envelope)) {
      throw const FormatException('invalid envelope');
    }
    return (text, envelope, answer);
  }
}
