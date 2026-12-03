import 'dart:convert';

import '../context/local_observer.dart';
import '../context/profile_writer.dart';
import '../local_models/local_model_manager.dart' show LocalModelException;
import '../personal/local_life.dart' show LifePersistence;
import 'local_memory_store.dart';

/// Notices what to remember in the user's own conversation messages with the
/// on-device model and saves it as observed memories: a short name and the
/// sentence the user said.
///
/// It runs only while memory extraction is routed to the on-device model, so
/// nothing it reads leaves the phone. The profile and timeline stay the cloud
/// model's: this writes to the memory store alone and never touches them.
/// While a cloud model is the route it reads nothing; it only steps aside:
/// every message the cloud model can see counts as read, and an observed
/// memory whose message the published profile or timeline now cites is
/// forgotten in favour of that better version.
class LocalMemoryObserver {
  LocalMemoryObserver({
    required this.localModel,
    required this.readMessages,
    required this.store,
    required this.persistence,
    required this.generate,
    this.publishedEvidence,
    this.busy,
    this.onChanged,
    this.cancel,
    DateTime Function()? now,
    this.maxBatches = 6,
    this.backlog = const Duration(days: 14),
  }) : now = now ?? DateTime.now;

  /// The on-device model memory extraction is routed to, or null while a
  /// cloud model (or none) is.
  final Future<String?> Function() localModel;

  /// The user's conversation messages as evidence records (`evidence_id`,
  /// `chat`, `relation`, `created_at` in epoch milliseconds, `text`).
  final Future<List<Map<String, dynamic>>> Function() readMessages;
  final LocalMemoryStore? Function() store;
  final LifePersistence persistence;

  /// One whole request on [model]; throws [LocalModelException] when the
  /// engine is taken, unloaded or in the background.
  final Future<String> Function(
    String model,
    List<Map<String, String>> turns,
    int maxTokens,
  )
  generate;

  /// Evidence ids the published profile and timeline cite right now.
  final Set<String> Function()? publishedEvidence;

  /// True while a reply is streaming to the user.
  final bool Function()? busy;
  final void Function()? onChanged;

  /// Cancels the background request in flight, if any. Called by [dispose].
  final void Function()? cancel;
  final DateTime Function() now;

  /// Batches read per [run]: a round stays a few seconds of the engine.
  final int maxBatches;

  /// How far back the first run reads. Older history waits for a cloud model.
  final Duration backlog;

  /// A single message is cut to this many characters for the model.
  static const maxMessageCharacters = 600;

  bool _running = false;
  bool _disposed = false;

  /// Stops any round in progress at its next step, cancels the request on the
  /// engine and refuses later rounds. Call before the store is closed.
  void dispose() {
    _disposed = true;
    try {
      cancel?.call();
    } catch (_) {}
  }

  Future<int?> _through() async {
    try {
      final raw = await persistence.read();
      final value = raw == null ? null : jsonDecode(raw);
      return value is Map && value['through'] is int
          ? value['through'] as int
          : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _save(int through) =>
      persistence.write(jsonEncode({'schema_version': 1, 'through': through}));

  /// Messages in time order cut into batches the model can hold; a batch
  /// never spans two conversations.
  static List<List<Map<String, dynamic>>> batches(
    List<Map<String, dynamic>> messages,
  ) {
    final result = <List<Map<String, dynamic>>>[];
    var size = 0;
    for (final message in messages) {
      final length = '${message['text']}'.length.clamp(0, maxMessageCharacters);
      if (result.isEmpty ||
          result.last.last['chat'] != message['chat'] ||
          size + length > localObservationBatchCharacters) {
        result.add([]);
        size = 0;
      }
      result.last.add(message);
      size += length;
    }
    return result;
  }

  Future<List<Map<String, dynamic>>> _selfMessages() async => [
    for (final message in await readMessages())
      if (message['relation'] == 'self' &&
          message['created_at'] is int &&
          message['evidence_id'] is String &&
          '${message['text'] ?? ''}'.trim().isNotEmpty)
        message,
  ]..sort((a, b) => (a['created_at'] as int).compareTo(b['created_at']));

  /// One round. Never throws: whatever stops it (the user's turn, the app
  /// leaving the foreground, a full store) leaves the rest for the next one.
  Future<void> run() async {
    if (_running) return;
    _running = true;
    try {
      final memory = store();
      if (_disposed || memory == null || !memory.available) return;
      final model = await localModel();
      if (_disposed || !memory.available) return;
      if (model == null) {
        if (busy?.call() ?? false) return;
        // Nothing to step aside from: no published evidence, or no observed
        // memory to retire. Skip reading every conversation.
        final cited = publishedEvidence?.call() ?? const <String>{};
        if (cited.isEmpty ||
            !memory.active.any(
              (e) => e.origin == LocalMemoryEntry.observedOrigin,
            )) {
          return;
        }
        final all = await _selfMessages();
        final saved = await _through();
        if (_disposed || !memory.available) return;
        if (await memory.retireObserved(cited) > 0) onChanged?.call();
        final latest = all.isEmpty ? null : all.last['created_at'] as int;
        if (latest != null && latest > (saved ?? 0)) await _save(latest);
        return;
      }
      final all = await _selfMessages();
      final saved = await _through();
      if (_disposed || !memory.available) return;
      var through = saved ?? now().subtract(backlog).millisecondsSinceEpoch;
      // Another device of a synced Space may have observed past this
      // device's watermark while it was the background owner (S7): skip to
      // the newest message an observed memory quotes, so handing the work
      // back does not observe the same messages twice.
      final quoted = {
        for (final entry in memory.active)
          if (entry.origin == LocalMemoryEntry.observedOrigin &&
              entry.source != null)
            entry.source!,
      };
      for (final message in all) {
        final at = message['created_at'] as int;
        if (at > through && quoted.contains(message['evidence_id'])) {
          through = at;
        }
      }
      // Source hashes are taken over the full text, before any cut (§8).
      final fullText = {
        for (final message in all)
          message['evidence_id'] as String: '${message['text']}',
      };
      final pending = [
        for (final message in all)
          if ((message['created_at'] as int) > through)
            {
              ...message,
              'text': '${message['text']}'.length > maxMessageCharacters
                  ? '${message['text']}'.substring(0, maxMessageCharacters)
                  : message['text'],
            },
      ];
      final groups = batches(pending);
      for (var index = 0; index < groups.length; index++) {
        // A round ends only between milliseconds: it finishes a group of
        // batches that share one, so the watermark never has to stop inside.
        if (index >= maxBatches &&
            groups[index].first['created_at'] !=
                groups[index - 1].last['created_at']) {
          break;
        }
        final batch = groups[index];
        if (_disposed || !memory.available || (busy?.call() ?? false)) return;
        final Map<String, dynamic> observed;
        try {
          observed = await observeLocally(
            batch,
            existing: [for (final entry in memory.active) entry.text],
            generate: (turns, maxTokens) => generate(model, turns, maxTokens),
          );
        } on LocalModelException {
          return;
        }
        if (_disposed || !memory.available) return;
        // A malformed answer is read as nothing to remember: the batch is not
        // worth holding every later message back for. Every message read is
        // committed as a source, with or without items.
        final results = await memory.observeBatch(
          sources: [
            for (final message in batch)
              (
                ref: message['evidence_id'] as String,
                text: fullText[message['evidence_id']]!,
              ),
          ],
          // A candidate cites each of the user's own messages it names; its
          // quote goes on the first of them only.
          items: [
            for (final item in ProfileWriter.batchCandidates(
              observed,
              batch,
            ).items)
              (
                text: item['label'] as String,
                quote: item['detail'] as String,
                sources: [
                  for (final ref
                      in (item['refs'] as List).cast<String>().toSet())
                    if (batch.any(
                      (message) =>
                          message['evidence_id'] == ref &&
                          message['relation'] == 'self',
                    ))
                      ref,
                ],
              ),
          ],
        );
        // Nothing committed (a closed or failing store, even for a batch
        // with no items): leave this batch and everything after it unread
        // rather than skip it for good.
        if (results == null) return;
        final added = results.contains(ObservedSave.saved);
        if (_disposed || !memory.available) return;
        // Messages of one millisecond may span two batches (another chat, or
        // the size limit): until the next batch has begun, stay just before
        // that millisecond so a stop in between never skips its rest.
        final last = batch.last['created_at'] as int;
        final shared =
            index + 1 < groups.length &&
            groups[index + 1].first['created_at'] == last;
        through = shared ? last - 1 : last;
        await _save(through);
        if (added) onChanged?.call();
      }
    } catch (_) {
      // Reading sources or the store failed; the next round starts over.
    } finally {
      _running = false;
    }
  }
}
