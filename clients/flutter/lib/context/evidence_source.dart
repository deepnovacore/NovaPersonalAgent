import 'package:flutter/foundation.dart';

import 'source_store.dart';

/// One place the profile and timeline may read from. A source hands out
/// records in the message shape the pipeline already uses:
/// `{evidence_id, chat, relation, created_at, local_date, text}`, with
/// `created_at` in epoch milliseconds. A record may stand for one message or
/// for a whole day of something (`local_date` then names that day).
///
/// A record may also carry `card`, a ready-made timeline card the host
/// publishes without a model (see `host_cards.dart`).
abstract class EvidenceSource {
  /// Stable identifier, also the middle part of this source's evidence ids.
  String get id;

  /// What the user calls this source.
  String name(String language);

  /// Whether the source can be read now. A source that is not ready is
  /// skipped; it never blocks the others.
  bool get ready;

  /// How long a record may be used after it was read. Null: for as long as
  /// the user keeps it on this phone.
  Duration? get retention;

  /// Records dated within [from, to), oldest first. A source of standing
  /// facts (what the user asked to remember) may return older ones.
  Future<List<Map<String, dynamic>>> read(DateTime from, DateTime to);

  /// The records with these evidence ids that are still readable.
  List<Map<String, dynamic>> byIds(Iterable<Object?> ids);
}

/// A source whose plain [read] answers a failure with no records (so the
/// profile reads on) but that can also report it: [readStrict] throws then.
/// The `sources` log reads strictly, as an empty answer there deletes.
abstract interface class StrictEvidenceSource implements EvidenceSource {
  Future<List<Map<String, dynamic>>> readStrict(DateTime from, DateTime to);
}

/// Set on the rows of a read that stopped short (the source holds more than
/// it returned): true for the evidence ids of records the read may have
/// missed. Such a record missing from the rows was not deleted, so the
/// `sources` log sends no delete for it; the rest of the read counts as whole.
final partialRead = Expando<bool Function(String evidenceId)>('partial read');

/// Evidence ids of every source but Feishu start with this.
const localEvidencePrefix = 'local:';

bool isLocalEvidence(Object? id) =>
    id is String && id.startsWith(localEvidencePrefix);

String localDay(DateTime time) {
  final local = time.toLocal();
  return '${local.year.toString().padLeft(4, '0')}-'
      '${local.month.toString().padLeft(2, '0')}-'
      '${local.day.toString().padLeft(2, '0')}';
}

/// A record of a source on this phone. [relation] is `self` for what the
/// user wrote or keeps, `app` for text NearSide wrote about the user.
Map<String, dynamic> localEvidenceRecord({
  required String source,
  required String id,
  required String chat,
  required String relation,
  required DateTime at,
  required String text,
  String? localDate,
  Map<String, dynamic>? card,
}) => {
  'evidence_id': '$localEvidencePrefix$source:$id',
  'source': source,
  'chat': '$source:$chat',
  // The stored-message fields the pipeline reads.
  'chat_id': '$localEvidencePrefix$source:$chat',
  'relation': relation,
  'sender_type': relation == 'app' ? 'app' : 'user',
  'sender_id': relation == 'self' ? 'self' : source,
  'mention': 'none',
  'created_at': at.millisecondsSinceEpoch,
  'local_date': localDate ?? localDay(at),
  'text': text,
  'status': 'available',
  'no_expiry': true,
  'card': ?card,
};

/// Feishu messages cached on this phone.
class FeishuEvidenceSource implements EvidenceSource {
  FeishuEvidenceSource(this.store, {this.connected});
  final SourceStore store;

  /// Whether the account is still authorized; unset reads as connected.
  final bool Function()? connected;

  @override
  String get id => 'feishu';
  @override
  String name(String language) => language == 'zh' ? '飞书' : 'Feishu';
  @override
  bool get ready => (connected?.call() ?? true) && store.sources.isNotEmpty;
  @override
  Duration get retention => const Duration(days: 30);

  Map<String, dynamic> _record(Map<String, dynamic> message) => {
    ...message,
    'source': id,
    'chat': message['chat_id'],
  };

  /// Reads past the processing grant; callers that send records to a model
  /// go through [EvidenceHub.read].
  @override
  Future<List<Map<String, dynamic>>> read(DateTime from, DateTime to) async => [
    for (final chat in store.sources)
      for (final message in store.messages(chat))
        if (message['status'] == 'available' &&
            (message['created_at'] as int) >= from.millisecondsSinceEpoch &&
            (message['created_at'] as int) < to.millisecondsSinceEpoch)
          _record(message),
  ]..sort((a, b) => (a['created_at'] as int).compareTo(b['created_at'] as int));

  @override
  List<Map<String, dynamic>> byIds(Iterable<Object?> ids) => [
    for (final message in store.messagesByEvidenceIds(
      ids.where((id) => !isLocalEvidence(id)),
    ))
      _record(message),
  ];
}

/// Everything the profile and timeline read: Feishu behind its own consent
/// and account fences, and the sources on this phone, which need neither.
class EvidenceHub {
  EvidenceHub(this.feishu, {this.ownSources})
    : feishuSource = FeishuEvidenceSource(feishu);

  /// Sources on this phone, set once the app has opened its stores. A hub
  /// built without its own list reads these.
  static List<EvidenceSource> localSources = const [];

  /// Rings when a phone source's records may have changed (the calendar read
  /// differently, the photo index moved); the `sources` log then asks for a
  /// round. Conversations ring through their store.
  static final changes = EvidenceChanges();

  /// Makes [sources] the phone sources hubs read.
  static void register(List<EvidenceSource> sources) => localSources = sources;

  /// Forgets [sources] unless another owner registered since: the next
  /// Space starts before the one it replaces is disposed.
  static void release(List<EvidenceSource> sources) {
    if (identical(localSources, sources)) localSources = const [];
  }

  final SourceStore feishu;
  final FeishuEvidenceSource feishuSource;

  /// This hub's own phone sources; unset reads [localSources].
  final List<EvidenceSource>? ownSources;
  List<EvidenceSource> get local => ownSources ?? localSources;

  DateTime now() => feishu.now();

  /// Whether Feishu messages may be sent to [provider] for the profile.
  bool feishuGranted(String provider) {
    if (feishu.sources.isEmpty) return false;
    try {
      feishu.validateProcessing(provider, 'profile', feishu.processingRevision);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Records of the ready sources on this phone: the last 30 days and what
  /// is already planned for the next 30.
  Future<List<Map<String, dynamic>>> readLocal() async {
    final seen = <String>{};
    final records = <Map<String, dynamic>>[
      for (final rows in (await readSources(
        local,
        now(),
        strict: false,
      )).values)
        for (final row in rows ?? const <Map<String, dynamic>>[])
          if (seen.add(row['evidence_id'] as String)) row,
    ];
    return records..sort(
      (a, b) => (a['created_at'] as int).compareTo(b['created_at'] as int),
    );
  }

  /// [readLocal] per source, for the `sources` log (space-source-sync §1.3):
  /// a source that is not ready, fails or outlasts [timeout] reads as null,
  /// never as an empty list, so its records are not taken for deleted (a
  /// [StrictEvidenceSource] is read strictly). Sources outside [only] are
  /// not read.
  Future<Map<String, List<Map<String, dynamic>>?>> readLocalBySource({
    Set<String>? only,
    Duration? timeout,
  }) => readSources(local, now(), only: only, timeout: timeout);

  /// The same over [sources] at [at], without a hub (the `sources` log reads
  /// the registered phone sources). [strict] false reads as the profile does:
  /// what a source could read of itself counts.
  static Future<Map<String, List<Map<String, dynamic>>?>> readSources(
    Iterable<EvidenceSource> sources,
    DateTime at, {
    Set<String>? only,
    Duration? timeout,
    bool strict = true,
  }) async {
    final from = at.subtract(localWindow), to = at.add(localWindow);
    final out = <String, List<Map<String, dynamic>>?>{};
    for (final source in sources) {
      if (only != null && !only.contains(source.id)) continue;
      if (!source.ready) {
        out[source.id] = null;
        continue;
      }
      final List<Map<String, dynamic>> rows;
      try {
        final read = strict && source is StrictEvidenceSource
            ? source.readStrict(from, to)
            : source.read(from, to);
        rows = await (timeout == null ? read : read.timeout(timeout));
      } catch (_) {
        // One unreadable source never hides the others.
        out[source.id] = null;
        continue;
      }
      final seen = <String>{};
      final kept = out[source.id] = [
        for (final row in rows)
          if (isLocalEvidence(row['evidence_id']) &&
              row['text'] is String &&
              (row['text'] as String).trim().isNotEmpty &&
              row['created_at'] is int &&
              seen.add(row['evidence_id'] as String))
            row,
      ];
      if (partialRead[rows] case final missed?) partialRead[kept] = missed;
    }
    return out;
  }

  /// How far back and ahead [readLocal] reads.
  static const localWindow = Duration(days: 30);

  /// What a run may read. Feishu messages keep exactly their stored fields:
  /// the fingerprints of earlier results are computed over them.
  /// Feishu is included only when [withFeishu]; its
  /// grant is checked by the store.
  Future<List<Map<String, dynamic>>> read(
    String provider, {
    required bool withFeishu,
    List<Map<String, dynamic>>? localRecords,
  }) async {
    final rows = <Map<String, dynamic>>[
      if (withFeishu)
        for (final message in await feishu.readAuthorizedEvidenceAsync(
          provider,
          'profile',
        ))
          message,
      ...localRecords ?? await readLocal(),
    ];
    // Ties in time keep one order every run: the aliases models see, and so
    // every saved stage, follow it.
    return rows..sort((a, b) {
      final time = (a['created_at'] as int).compareTo(b['created_at'] as int);
      return time != 0
          ? time
          : '${a['evidence_id']}'.compareTo('${b['evidence_id']}');
    });
  }

  /// Still-readable originals by id. [feishuAllowed] false leaves Feishu out.
  List<Map<String, dynamic>> byIds(
    Iterable<Object?> ids, {
    bool feishuAllowed = true,
  }) {
    final wanted = ids.whereType<String>().toSet();
    final localIds = wanted.where(isLocalEvidence).toSet();
    return [
      if (feishuAllowed)
        for (final message in feishu.messagesByEvidenceIds(
          wanted.difference(localIds),
        ))
          message,
      if (localIds.isNotEmpty)
        for (final source in local)
          if (source.ready)
            for (final row in source.byIds(localIds))
              if (localIds.contains(row['evidence_id'])) row,
    ];
  }

  /// The display name of the source [record] came from.
  String sourceName(Map record, String language) {
    final id = record['source'];
    if (id == null || id == 'feishu') return feishuSource.name(language);
    for (final source in local) {
      if (source.id == id) return source.name(language);
    }
    return language == 'zh' ? '本机' : 'This phone';
  }

  /// Names of the sources that currently hold records, for progress text.
  List<String> sourceNames(Iterable<Map> records, String language) =>
      {for (final record in records) sourceName(record, language)}.toList();
}

class EvidenceChanges extends ChangeNotifier {
  void changed() => notifyListeners();
}
