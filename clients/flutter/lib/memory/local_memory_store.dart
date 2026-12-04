import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../ledger/ledger.dart';
import '../ledger/primitives.dart' show fold, keyedId, textHash;
import '../personal/local_life.dart';
import '../protocol/request_id.dart';

final class LocalMemoryEntry {
  const LocalMemoryEntry({
    required this.id,
    required this.kind,
    required this.text,
    required this.quote,
    required this.createdAt,
    this.forgottenAt,
    this.origin,
    this.source,
  });
  final String id, kind, text, quote;

  /// [observedOrigin] for a memory the on-device model noticed in a
  /// conversation; null for one the user asked for or a persona seeded. Only
  /// an observed memory is ever replaced automatically.
  final String? origin;

  /// The evidence id of the message an observed memory quotes.
  final String? source;
  static const observedOrigin = 'observed';
  final DateTime createdAt;
  final DateTime? forgottenAt;

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind,
    'text': text,
    'quote': quote,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'forgottenAt': forgottenAt?.toUtc().toIso8601String(),
    'origin': ?origin,
    'source': ?source,
  };

  factory LocalMemoryEntry.fromJson(Map<String, dynamic> value) {
    final entry = LocalMemoryEntry(
      id: value['id'] as String,
      kind: value['kind'] as String,
      text: value['text'] as String,
      quote: value['quote'] as String,
      createdAt: DateTime.parse(value['createdAt'] as String),
      forgottenAt: value['forgottenAt'] == null
          ? null
          : DateTime.parse(value['forgottenAt'] as String),
      origin: value['origin'] as String?,
      source: value['source'] as String?,
    );
    if (entry.id.isEmpty ||
        (entry.origin != null && entry.origin != observedOrigin) ||
        (entry.source?.length ?? 0) > 512 ||
        entry.id.length > 256 ||
        !['fact', 'preference'].contains(entry.kind) ||
        entry.text.runes.length > 200 ||
        (entry.forgottenAt == null &&
            (entry.text.trim().isEmpty || entry.quote.trim().isEmpty)) ||
        (entry.forgottenAt != null &&
            (entry.text.isNotEmpty || entry.quote.isNotEmpty))) {
      throw const FormatException('invalid_memory');
    }
    return entry;
  }
}

/// What [LocalMemoryStore.observe] did. Only [failed] means the observation
/// was lost and must be tried again; the rest are final answers.
enum ObservedSave { saved, duplicate, invalid, failed }

final class LocalMemoryFailure implements Exception {
  const LocalMemoryFailure(this.code);
  final String code;
}

/// The memory section of a Space ledger (09-ledger-spec.md §8). Holds no
/// state of its own: every read is a view of [Ledger.entries] and every
/// change one ledger op, serialized through this store's queue.
final class LocalMemoryStore {
  /// A private ledger in [persistence], which may still hold a legacy
  /// `local_memory.json`: the first open migrates it in place.
  LocalMemoryStore(LifePersistence persistence)
    : this._(
        Ledger(
          persistence,
          space: privateSpace,
          inlineLegacy: LedgerLegacyKind.memory,
        ),
        true,
      );

  /// A store on a ledger owned by someone else, who opens and closes it.
  LocalMemoryStore.onLedger(Ledger ledger) : this._(ledger, false);

  LocalMemoryStore._(this._ledger, this._private);

  /// The space id of a private ledger.
  static const privateSpace = 'local';

  final Ledger _ledger;
  final bool _private;
  LifePersistence get persistence => _ledger.persistence;
  bool get _ownsLedger => _ledger.owns;
  Future<void>? _closing;
  final _forgetListeners = <FutureOr<void> Function()>{};
  final _retireListeners = <void Function()>{};

  /// Explicit (user or persona) memories are capped; observed ones are not.
  static const explicitLimit = 200;

  static bool _observed(LocalMemoryEntry e) =>
      e.origin == LocalMemoryEntry.observedOrigin;
  int get _explicitCount =>
      _all.where((e) => e.forgottenAt == null && !_observed(e)).length;

  /// Told once after observed memories were retired in the background. Unlike
  /// a forget listener this is no revocation: nothing is fenced or cancelled.
  void addRetireListener(void Function() listener) =>
      _retireListeners.add(listener);
  void removeRetireListener(void Function() listener) =>
      _retireListeners.remove(listener);

  static const forgetListenerDeadline = Duration(seconds: 5);

  /// Listeners must fence synchronously, then bound any asynchronous shutdown.
  void addForgetListener(FutureOr<void> Function() listener) =>
      _forgetListeners.add(listener);
  void removeForgetListener(FutureOr<void> Function() listener) =>
      _forgetListeners.remove(listener);
  Future<void> _tail = Future.value();
  bool _opened = false, _closed = false;
  String? _recoveryCleanupError;
  String? get recoveryCleanupError => _recoveryCleanupError;
  String? _forgetListenerError;
  String? get forgetListenerError => _forgetListenerError;

  // ---- ledger mapping ----

  static String _syntheticRef(String id) => 'legacy:memory:$id';

  /// Memory entries in ledger insertion order, forgotten ones included;
  /// retired (`deleted: system`) and non-memory entries left out.
  List<LocalMemoryEntry> get _all {
    if (!available) return const [];
    return [
      for (final value in _ledger.entries.values) ?_entryOf(value as Map),
    ];
  }

  static LocalMemoryEntry? _entryOf(Map value) {
    final id = value['id'], kind = value['kind'], deleted = value['deleted'];
    if (id is! String || (kind != 'fact' && kind != 'preference')) return null;
    if (deleted == 'system') return null;
    final forgotten = deleted == 'user';
    final text = (value['content'] as Map)['text'];
    if (!forgotten && text is! String) return null;
    final evidence = value['evidence'] as List;
    final first = evidence.isEmpty ? null : evidence.first as Map;
    final ref = first?['ref'], quote = first?['quote'];
    return LocalMemoryEntry(
      id: id,
      kind: kind as String,
      text: text is String ? text : '',
      quote: quote is String ? quote : '',
      createdAt: DateTime.parse(value['created_at'] as String),
      forgottenAt: forgotten
          ? DateTime.parse(value['updated_at'] as String)
          : null,
      origin: value['origin'] == 'inferred'
          ? LocalMemoryEntry.observedOrigin
          : null,
      source: ref is String && ref != _syntheticRef(id) ? ref : null,
    );
  }

  LocalMemoryEntry? _entry(String id) {
    final value = _ledger.entries[id];
    return value is Map ? _entryOf(value) : null;
  }

  /// An explicit write: `entry.put` by the user, citing the synthetic ref
  /// legacy_import.dart gives explicit rows, and [hash] of the utterance it
  /// came from when known: forgetting the entry then fences that utterance
  /// against extraction (§5.1 rule 4).
  Future<LedgerAppend> _putExplicit(
    String id,
    String kind,
    String text,
    String quote, {
    String? hash,
  }) {
    final op = _explicitPut(id, kind, text, quote, hash: hash);
    return _append(op.type, op.by, op.body);
  }

  static LedgerOpSpec _explicitPut(
    String id,
    String kind,
    String text,
    String quote, {
    DateTime? at,
    String? hash,
  }) => (
    type: 'entry.put',
    by: 'user',
    at: at,
    body: {
      'entry': id,
      'kind': kind,
      'origin': 'stated',
      'content': {'text': text},
      'evidence': [
        {'ref': _syntheticRef(id), 'quote': quote, 'hash': ?hash},
      ],
    },
  );

  /// One op that must be accepted; anything else is a [LocalMemoryFailure].
  Future<LedgerAppend> _append(
    String type,
    String by,
    Map<String, dynamic> body, {
    DateTime? at,
  }) async {
    if (!available) throw const LocalMemoryFailure('memory_unavailable');
    final LedgerAppend result;
    try {
      result = await _ledger.append(type: type, by: by, body: body, at: at);
    } catch (_) {
      throw const LocalMemoryFailure('memory_unavailable');
    }
    if (!result.accepted) throw const LocalMemoryFailure('invalid_memory');
    return result;
  }

  /// [ops] in one write, all or nothing; anything else is a
  /// [LocalMemoryFailure].
  Future<void> _appendAll(List<LedgerOpSpec> ops) async {
    try {
      await _ledger.appendAll(ops, allOrNothing: true);
    } on LedgerFailure catch (failure) {
      throw LocalMemoryFailure(
        failure.code == 'batch_rejected'
            ? 'invalid_memory'
            : 'memory_unavailable',
      );
    } catch (_) {
      throw const LocalMemoryFailure('memory_unavailable');
    }
  }

  // ---- lifecycle ----

  /// [pending] false skips the ledger's abandoned temporary files: a
  /// writable [Ledger.open] has just purged them.
  Future<void> _purgeRecoveryFiles({
    bool invalidateTransfers = false,
    bool pending = true,
  }) async {
    // Called only inside our serial queue, never alongside our own write.
    if (!_ownsLedger) return;
    _recoveryCleanupError = null;
    if (invalidateTransfers) {
      try {
        await _invalidateNativeTransfers();
      } catch (_) {
        _recoveryCleanupError = 'memory_recovery_cleanup_failed';
      }
    }
    await _purgeOrphanedModelResults();
    if (!pending || persistence is! FileLifePersistence) return;
    try {
      await (persistence as FileLifePersistence).purgeAbandonedPendingFiles();
    } catch (_) {
      _recoveryCleanupError = 'memory_recovery_cleanup_failed';
    }
  }

  // NativeModelTransfer.folder uses Application Support/spaces/<id>/ModelTransfers,
  // the same Space parent as the ledger file. Orphan results are never replayed.
  Future<void> _purgeOrphanedModelResults() async {
    if (persistence is! FileLifePersistence) return;
    final parent = (persistence as FileLifePersistence).file.parent;
    final directory = Directory('${parent.path}/ModelTransfers');
    try {
      final type = await FileSystemEntity.type(
        directory.path,
        followLinks: false,
      );
      if (type == FileSystemEntityType.notFound) return;
      if (type != FileSystemEntityType.directory) {
        throw const FileSystemException('invalid_recovery_directory');
      }
      await for (final file in directory.list(followLinks: false)) {
        if (file is File && file.path.endsWith('.result')) {
          try {
            await file.delete();
          } catch (_) {
            _recoveryCleanupError = 'memory_recovery_cleanup_failed';
          }
        }
      }
    } catch (_) {
      _recoveryCleanupError = 'memory_recovery_cleanup_failed';
    }
  }

  Future<void> _invalidateNativeTransfers() async {
    if (defaultTargetPlatform != TargetPlatform.iOS ||
        persistence is! FileLifePersistence) {
      return;
    }
    final parent = (persistence as FileLifePersistence).file.parent;
    final spaceId = parent.uri.pathSegments.where((s) => s.isNotEmpty).last;
    await const MethodChannel('nova/space_scope')
        .invokeMethod<void>('invalidateModelTransfers', {'spaceId': spaceId})
        .timeout(forgetListenerDeadline);
  }

  bool get available => !_closed && _ledger.available;

  /// Stops new operations immediately and drains already queued writes. A
  /// private ledger is closed at once, so a reopened store on the same file
  /// waits for the drain and then takes over.
  Future<void> close() {
    _closed = true;
    final ledger = _private ? _ledger.close() : null;
    return _closing ??= _tail.then((_) => ledger);
  }

  /// Recovery is explicit, never called by open or tools. Preserve the original
  /// bytes (including invalid UTF-8) before replacing an unavailable file.
  /// On a shared ledger this clears the whole ledger (§8).
  Future<void> resetUnavailable() => _serial(() async {
    if (!_opened ||
        !_ownsLedger ||
        _ledger.available ||
        persistence is! FileLifePersistence) {
      throw const LocalMemoryFailure('memory_reset_unavailable');
    }
    // Explicit recovery must revoke native requests before preserving/resetting
    // the ledger. Unlike forget, no commit has occurred: failure aborts reset.
    await _invalidateNativeTransfers();
    await _purgeRecoveryFiles();
    try {
      await _ledger.resetUnavailable();
    } on LedgerFailure {
      throw const LocalMemoryFailure('memory_reset_unavailable');
    }
  });

  Future<T> _serial<T>(Future<T> Function() work) {
    final result = _tail.then((_) {
      if (_closed) throw const LocalMemoryFailure('memory_unavailable');
      return work();
    });
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  /// A second live owner fails closed (available == false). A closing owner
  /// retains ownership through its drain; only then may a new store take over.
  /// A shared ledger is opened by its owner, not here.
  Future<void> open() => _serial(() async {
    if (_opened) return;
    _opened = true;
    if (_private) await _ledger.open();
    await _purgeRecoveryFiles(pending: false);
  });

  /// Seeds only the reserved persona IDs. An ID already in the ledger in any
  /// state (live, forgotten or retired) counts as imported.
  Future<void> seedPersona(Iterable<LocalMemoryEntry> entries) =>
      _serial(() async {
        if (!available) throw const LocalMemoryFailure('memory_unavailable');
        final seen = _ledger.entries.keys.toSet();
        final fresh = <LocalMemoryEntry>[];
        for (final entry in entries) {
          if (!entry.id.startsWith('persona:') || entry.forgottenAt != null) {
            throw const LocalMemoryFailure('invalid_memory');
          }
          if (seen.add(entry.id)) {
            fresh.add(LocalMemoryEntry.fromJson(entry.toJson()));
          }
        }
        if (fresh.isEmpty) return;
        if (_explicitCount + fresh.length > explicitLimit) {
          throw const LocalMemoryFailure('memory_full');
        }
        // One write for the whole seed, all or nothing, as before the
        // ledger. The persona's own date stays its createdAt (op `at` is
        // data).
        await _appendAll([
          for (final entry in fresh)
            _explicitPut(
              entry.id,
              entry.kind,
              entry.text,
              entry.quote,
              at: entry.createdAt,
            ),
        ]);
      });

  Future<LocalMemoryEntry> save({
    required String kind,
    required String text,
    required String quote,
    required String? userUtterance,
  }) => _serial(() async {
    if (!available) throw const LocalMemoryFailure('memory_unavailable');
    if (quote.trim().isEmpty ||
        userUtterance == null ||
        !userUtterance.contains(quote)) {
      throw const LocalMemoryFailure('invalid_source_quote');
    }
    if (!['fact', 'preference'].contains(kind) ||
        text.trim().isEmpty ||
        text.runes.length > 200) {
      throw const LocalMemoryFailure('invalid_memory');
    }
    if (_explicitCount >= explicitLimit) {
      throw const LocalMemoryFailure('memory_full');
    }
    final id = requestId();
    final result = await _putExplicit(
      id,
      kind,
      text,
      quote,
      hash: textHash(_ledger.space, userUtterance),
    );
    // Built from the op, not read back: a close may already hide the state.
    return LocalMemoryEntry(
      id: id,
      kind: kind,
      text: text,
      quote: quote,
      createdAt: DateTime.parse(result.at!),
    );
  });

  static bool _validObservation(String text, String quote, String source) =>
      !(text.trim().isEmpty ||
          text.runes.length > 200 ||
          quote.trim().isEmpty ||
          source.isEmpty ||
          source.length > 512);

  /// Saves a memory the on-device model noticed: [text] names it, [quote] is
  /// what the user said and [source] the evidence id of that message. An
  /// observation never throws; see [ObservedSave].
  Future<ObservedSave> observe({
    required String text,
    required String quote,
    required String source,
  }) async => (await _observe(text: text, quote: quote, source: source)).$1;

  /// [observe] for callers that want the saved entry: null unless saved.
  Future<LocalMemoryEntry?> saveObserved({
    required String text,
    required String quote,
    required String source,
  }) async => (await _observe(text: text, quote: quote, source: source)).$2;

  Future<(ObservedSave, LocalMemoryEntry?)> _observe({
    required String text,
    required String quote,
    required String source,
  }) async {
    try {
      return await _serial(() async {
        if (!available) return (ObservedSave.failed, null);
        if (!_validObservation(text, quote, source)) {
          return (ObservedSave.invalid, null);
        }
        if (_liveFacts().contains(fold(text))) {
          // Already remembered: nothing is written (§8).
          return (ObservedSave.duplicate, null);
        }
        final id = keyedId('fact', text);
        final cur = _ledger.entries[id];
        final LedgerAppend result;
        try {
          result = await _ledger.append(
            type: 'entry.put',
            by: 'model',
            body: {
              'entry': id,
              'kind': 'fact',
              'origin': 'inferred',
              'content': {'text': text},
              'evidence': [
                {'ref': source, 'quote': quote},
              ],
              if (cur is Map) 'base': cur['op'],
            },
          );
        } catch (_) {
          return (ObservedSave.failed, null);
        }
        if (result.outcome == LedgerOutcome.applied) {
          return (
            ObservedSave.saved,
            LocalMemoryEntry(
              id: id,
              kind: 'fact',
              text: text,
              quote: quote,
              createdAt: DateTime.parse(
                cur is Map ? cur['created_at'] as String : result.at!,
              ),
              origin: LocalMemoryEntry.observedOrigin,
              source: source,
            ),
          );
        }
        return switch (result.reason) {
          'stale' => (ObservedSave.failed, null),
          // Forgotten by the user, or protected (§5.1 rules 2, 4-7): final.
          'rejected' => (ObservedSave.duplicate, null),
          _ => (ObservedSave.invalid, null),
        };
      });
    } on LocalMemoryFailure {
      // A closed store.
      return (ObservedSave.failed, null);
    }
  }

  /// Whether an extraction round, on any device, already read [ref].
  bool receipted(String ref) => _ledger.receipts.containsKey(ref);

  /// The folded texts of the live facts, whoever wrote them: an observation
  /// (always a fact) folding the same is a duplicate (§8).
  Set<String> _liveFacts() => {
    for (final value in _ledger.entries.values)
      if (value is Map && value['kind'] == 'fact' && value['deleted'] == null)
        if ((value['content'] as Map)['text'] case final String text)
          fold(text),
  };

  /// One extraction round over [sources] (every message read, with its full
  /// text) as a single `extract.commit` (§5.4): each source gets a receipt,
  /// each new fact one put. Results follow [items]. Null when nothing was
  /// committed (a failed or closed store, a lost race): the sources stay
  /// unread. Never throws.
  ///
  /// An item whose text folds the same as a live fact (§8) writes nothing
  /// and is reported [ObservedSave.duplicate]; its sources still get their
  /// receipts. Items landing on one new entry share its put: each source is
  /// cited once, in order, an item's quote only on its own first source.
  Future<List<ObservedSave>?> observeBatch({
    required List<({String ref, String text})> sources,
    required List<({String text, String quote, List<String> sources})> items,
  }) async {
    try {
      return await _serial(() => _observeBatch(sources, items));
    } on LocalMemoryFailure {
      return null;
    }
  }

  Future<List<ObservedSave>?> _observeBatch(
    List<({String ref, String text})> sources,
    List<({String text, String quote, List<String> sources})> items,
  ) async {
    if (!available) return null;
    // Hashed over the full message text (§8), first occurrence of a ref wins.
    final hashes = <String, String>{};
    for (final source in sources) {
      if (source.ref.isEmpty || hashes.containsKey(source.ref)) continue;
      hashes[source.ref] = textHash(_ledger.space, source.text);
    }
    // A second pass only after a commit lost a race to another receipt.
    for (var attempt = 0; attempt < 2; attempt++) {
      final results = List.filled(items.length, ObservedSave.duplicate);
      final pending = {
        for (final e in hashes.entries)
          if (!_ledger.receipts.containsKey(e.key)) e.key: e.value,
      };
      final remembered = _liveFacts();
      // One put per new entry, keyed by its id (the folded text).
      final puts = <String, Map<String, dynamic>>{};
      final putOf = <int, String>{};
      for (final (i, item) in items.indexed) {
        if (item.sources.isEmpty ||
            item.sources.any(
              (source) =>
                  !_validObservation(item.text, item.quote, source) ||
                  !hashes.containsKey(source),
            )) {
          results[i] = ObservedSave.invalid;
          continue;
        }
        final cited = item.sources.where(pending.containsKey).toList();
        if (cited.isEmpty || remembered.contains(fold(item.text))) continue;
        final id = keyedId('fact', item.text);
        if (!puts.containsKey(id)) {
          final cur = _ledger.entries[id];
          puts[id] = {
            'entry': id,
            'kind': 'fact',
            'origin': 'inferred',
            'content': {'text': item.text},
            'evidence': <dynamic>[],
            if (cur is Map) 'base': cur['op'],
          };
          putOf[i] = id;
        }
        final evidence = puts[id]!['evidence'] as List;
        for (final (j, ref) in cited.indexed) {
          if (evidence.any((e) => (e as Map)['ref'] == ref)) continue;
          evidence.add({'ref': ref, if (j == 0) 'quote': item.quote});
        }
      }
      if (pending.isEmpty) return results;
      final LedgerAppend result;
      try {
        result = await _ledger.append(
          type: 'extract.commit',
          by: 'model',
          body: {
            'sources': [
              for (final e in pending.entries) {'ref': e.key, 'hash': e.value},
            ],
            'puts': puts.values.toList(),
          },
        );
      } catch (_) {
        return null;
      }
      if (result.outcome == LedgerOutcome.applied) {
        // A put the commit refused as final (§5.4 step 4) left its entry's op
        // alone.
        for (final MapEntry(key: i, value: id) in putOf.entries) {
          final entry = _ledger.entries[id];
          results[i] = entry is Map && entry['op'] == result.id
              ? ObservedSave.saved
              : ObservedSave.duplicate;
        }
        return results;
      }
      if (result.reason == 'receipted' && attempt == 0) continue;
      if (result.reason == 'stale' || result.reason == 'receipted') {
        return null;
      }
      return List.filled(items.length, ObservedSave.invalid);
    }
    return null;
  }

  void _notifyRetired() {
    for (final listener in _retireListeners.toList()) {
      try {
        listener();
      } catch (_) {}
    }
  }

  /// Retires the observed memories that quote one of [sources]: something
  /// better now stands for those messages. Memories the user asked for are
  /// never touched. This is bookkeeping, not a revocation by the user: no
  /// transfer invalidation and no forget listeners. Returns how many were
  /// retired (0 when the store is unavailable).
  Future<int> retireObserved(Set<String> sources) async {
    if (sources.isEmpty) return 0;
    try {
      final retired = await _serial(() async {
        if (!available) return 0;
        final targets = <(String, Object?)>[
          for (final value in _ledger.entries.values)
            if (value is Map &&
                (value['kind'] == 'fact' || value['kind'] == 'preference') &&
                value['deleted'] == null &&
                value['written_by'] == 'model' &&
                (value['evidence'] as List).any(
                  (e) => sources.contains((e as Map)['ref']),
                ))
              (value['id'] as String, value['op']),
        ];
        if (targets.isEmpty) return 0;
        // One silent write for all, as before the ledger.
        try {
          final results = await _ledger.appendAll([
            for (final (id, op) in targets)
              (
                type: 'entry.retire',
                by: 'system',
                body: {'entry': id, 'base': op},
                at: null,
              ),
          ]);
          return results
              .where((r) => r.outcome == LedgerOutcome.applied)
              .length;
        } catch (_) {
          return 0;
        }
      });
      if (retired > 0) _notifyRetired();
      return retired;
    } on LocalMemoryFailure {
      return 0;
    }
  }

  /// Everything remembered and not forgotten, oldest first.
  List<LocalMemoryEntry> get active => [
    for (final entry in _all)
      if (entry.forgottenAt == null) entry,
  ];

  List<LocalMemoryEntry> recall(String query, {int limit = 5}) {
    if (!available || limit <= 0) return [];
    final terms = RegExp(
      r'[a-z0-9_]{2,}|[\u3400-\u4dbf\u4e00-\u9fff]{2}',
    ).allMatches(_normalize(query)).map((m) => m.group(0)!).toSet();
    if (terms.isEmpty) return [];
    final matches = _all.reversed.where((e) {
      if (e.forgottenAt != null) return false;
      final text = _normalize(e.text);
      return terms.where(text.contains).length / terms.length >= 0.25;
    }).toList();
    return [
      ...matches.where((e) => !_observed(e)),
      ...matches.where(_observed),
    ].take(limit).toList();
  }

  /// A memory the user wrote themself, from the memory page. Their own words
  /// are its quote.
  Future<LocalMemoryEntry> addManual(String text, {String kind = 'fact'}) =>
      _serial(() async {
        if (!available) throw const LocalMemoryFailure('memory_unavailable');
        final clean = text.trim();
        if (!['fact', 'preference'].contains(kind) ||
            clean.isEmpty ||
            clean.runes.length > 200) {
          throw const LocalMemoryFailure('invalid_memory');
        }
        if (_explicitCount >= explicitLimit) {
          throw const LocalMemoryFailure('memory_full');
        }
        final id = requestId();
        final result = await _putExplicit(id, kind, clean, clean);
        return LocalMemoryEntry(
          id: id,
          kind: kind,
          text: clean,
          quote: clean,
          createdAt: DateTime.parse(result.at!),
        );
      });

  /// Rewrites what a memory says, keeping when and from what it was learned.
  /// An observed memory the user corrected is theirs now: it is never
  /// replaced automatically again. The old wording is revoked like [forget]:
  /// a forget and the new put land in one write, so the ledger redacts the
  /// earlier puts (§6) and fences their source utterances against extraction.
  Future<LocalMemoryEntry> update(String id, String text) => _serial(() async {
    if (!available) throw const LocalMemoryFailure('memory_unavailable');
    final clean = text.trim();
    if (clean.isEmpty || clean.runes.length > 200) {
      throw const LocalMemoryFailure('invalid_memory');
    }
    final old = _entry(id);
    if (old == null || old.forgottenAt != null) {
      throw const LocalMemoryFailure('memory_not_found');
    }
    if (old.text == clean) return old;
    if (_observed(old) && _explicitCount >= explicitLimit) {
      throw const LocalMemoryFailure('memory_full');
    }
    // A stated put by the user on the same entry, keeping its evidence: the
    // source it was learned from survives the correction. A quote that was
    // the memory's own wording (one added by hand) follows the new wording.
    final evidence = [
      for (final item in (_ledger.entries[id] as Map)['evidence'] as List)
        {
          ...(item as Map).cast<String, dynamic>(),
          if (item['quote'] == old.text) 'quote': clean,
        },
    ];
    await _appendAll([
      (type: 'entry.forget', by: 'user', body: {'entry': id}, at: null),
      (
        type: 'entry.put',
        by: 'user',
        at: null,
        body: {
          'entry': id,
          'kind': old.kind,
          'origin': 'stated',
          'content': {'text': clean},
          'evidence': evidence,
        },
      ),
    ]);
    final entry =
        _entry(id) ??
        LocalMemoryEntry(
          id: old.id,
          kind: old.kind,
          text: clean,
          quote: old.quote == old.text ? clean : old.quote,
          createdAt: old.createdAt,
          source: old.source,
        );
    await _revoked();
    return entry;
  });

  Future<void> forget(String id) => _serial(() async {
    if (!available) throw const LocalMemoryFailure('memory_unavailable');
    final entry = _entry(id);
    if (entry == null) throw const LocalMemoryFailure('memory_not_found');
    if (entry.forgottenAt == null) {
      // The ledger redacts the earlier ops in the same write (§6). An entry
      // not keyed by its name also leaves a forgotten one on that key, so a
      // later extraction of the same name is refused (§8). A live entry on
      // the key (this one, when keyed) is a memory of its own.
      final key = keyedId(entry.kind, entry.text);
      final fenced = _ledger.entries[key];
      final fence =
          entry.text.isNotEmpty &&
          (fenced is! Map || fenced['deleted'] == 'system');
      await _appendAll([
        (type: 'entry.forget', by: 'user', body: {'entry': id}, at: null),
        if (fence) ...[
          (
            type: 'entry.put',
            by: 'user',
            at: null,
            body: {
              'entry': key,
              'kind': entry.kind,
              'origin': 'stated',
              'content': {'text': entry.text},
              'evidence': <dynamic>[],
            },
          ),
          (type: 'entry.forget', by: 'user', body: {'entry': key}, at: null),
        ],
      ]);
    }
    await _revoked();
  });

  /// After words the user took back are committed away: nothing in flight may
  /// still carry them.
  Future<void> _revoked() async {
    await _purgeRecoveryFiles(invalidateTransfers: true);
    // A committed tombstone must not leave the ledger/retirement queue blocked
    // by a consumer. Report only fixed diagnostic codes, never exception text.
    _forgetListenerError = null;
    await Future.wait(
      _forgetListeners.toList().map((listener) async {
        try {
          await Future<void>.sync(listener).timeout(forgetListenerDeadline);
        } on TimeoutException {
          _forgetListenerError = 'memory_invalidation_timeout';
        } catch (_) {
          _forgetListenerError ??= 'memory_invalidation_failed';
        }
      }),
    );
  }

  /// JSON data, not instructions. Whole entries keep the bounded value valid JSON.
  String summary({int maxChars = 600}) {
    if (!available || maxChars < 2) return '';
    final entries = _all.reversed.where((e) => e.forgottenAt == null).toList();
    final explicit = entries.where((e) => !_observed(e));
    final noticed = entries.where(_observed);
    final ordered = [
      ...explicit.where((e) => e.kind == 'preference'),
      ...explicit.where((e) => e.kind == 'fact'),
      ...noticed.where((e) => e.kind == 'preference'),
      ...noticed.where((e) => e.kind == 'fact'),
    ];
    final items = <Map<String, String>>[];
    var result = '';
    for (final entry in ordered) {
      final item = {'kind': entry.kind, 'text': entry.text};
      final candidate = jsonEncode([
        ...items,
        item,
      ]).replaceAll('<', r'\u003c').replaceAll('>', r'\u003e');
      if (candidate.length > maxChars) continue;
      items.add(item);
      result = candidate;
    }
    return result;
  }
}

// Dependency-free compatibility folding for full-width ASCII and spaces, plus
// case folding. This is deliberately not a full Unicode NFKC implementation.
String _normalize(String text) => String.fromCharCodes(
  text.runes.map(
    (c) => c >= 0xff01 && c <= 0xff5e
        ? c - 0xfee0
        : c == 0x3000
        ? 0x20
        : c,
  ),
).toLowerCase();
