import 'dart:async';
import 'dart:convert';

import '../context/local_publication.dart';
import '../personal/local_life.dart';
import '../personal/life_reducer.dart';
import '../sync/derived_log.dart' show DerivedResults;
import 'display_contract.dart'
    show parseProfileContract, parseTimelineCardContract, profileEntryKey;
import 'evidence_source.dart';
import 'source_store.dart';
import 'profile_entries.dart';
import 'timeline_brief.dart';
import 'timeline_time.dart';
import 'profile_validation.dart';
export 'profile_validation.dart';
export 'profile_entries.dart' show profileSectionLabels;

bool _trustedTimeline(dynamic entry) =>
    entry is Map &&
    (entry['kind'] != 'timeline' ||
        entry['policy_revision'] is int && entry['policy_revision'] >= 2);

String? profileRepairReason(Object error) {
  if (error is FormatException) return 'invalid_projection';
  const correctable = {
    'invalid_projection',
    'ungrounded_projection',
    'invalid_projection_kind',
    'invalid_profile_category',
    'profile_requires_self_evidence',
    'timeline_time_not_grounded',
    'invalid_profile_time',
    'unread_context',
    'missing_timeline',
    'partial_profile_todo_unsupported',
  };
  return error is StateError && correctable.contains(error.message)
      ? error.message
      : null;
}

final _displayAlias = RegExp(
  r'(?<![A-Za-z0-9_])[pc]\d{1,5}(?![A-Za-z0-9_])',
  caseSensitive: false,
);
final _displayIpv4 = RegExp(
  r'(?<![A-Za-z0-9_.])(?:\d{1,3}\.){3}\d{1,3}(?![A-Za-z0-9_.])',
);
final _displayLocalhost = RegExp(
  r'(?<![A-Za-z0-9_-])localhost(?![A-Za-z0-9_-])',
  caseSensitive: false,
);

void _validateDisplayQuality(
  Map item,
  int index,
  Map originals,
  List<String> knownText,
) {
  final citedText = [
    for (final ref in item['evidence_ids'] as List)
      if (originals[ref]['text'] is String) originals[ref]['text'] as String,
  ];
  void check(String text, String field) {
    void reject(String reason) => throw ProfileValidationFailure(
      'ungrounded_projection',
      {'path': 'entries[$index].$field', 'reason': reason},
    );
    for (final alias in _displayAlias.allMatches(text)) {
      final originalToken = RegExp(
        r'(?<![A-Za-z0-9_])' + RegExp.escape(alias[0]!) + r'(?![A-Za-z0-9_])',
        caseSensitive: false,
      );
      // A token the card being revised already showed (from its own sources
      // then) is not a leaked alias either.
      if (!citedText.any(originalToken.hasMatch) &&
          !knownText.any(originalToken.hasMatch)) {
        reject('internal_alias');
      }
    }
    if (_displayLocalhost.hasMatch(text)) {
      reject('local_address');
    }
    for (final match in _displayIpv4.allMatches(text)) {
      final octets = match[0]!.split('.').map(int.parse).toList();
      if (octets.any((n) => n > 255)) continue;
      final local =
          octets[0] == 10 ||
          octets[0] == 127 ||
          octets[0] == 172 && octets[1] >= 16 && octets[1] <= 31 ||
          octets[0] == 192 && octets[1] == 168;
      if (!local) continue;
      // Explicit, source-backed product versions are not network addresses.
      final prefix = text.substring(
        match.start > 20 ? match.start - 20 : 0,
        match.start,
      );
      final version = RegExp(
        r'(?:版本|version|ver\.?)\s*[:：]?\s*$',
        caseSensitive: false,
      ).hasMatch(prefix);
      if (version && citedText.any((source) => source.contains(match[0]!))) {
        continue;
      }
      reject('local_address');
    }
  }

  final brief = item['brief'];
  if (brief is Map) {
    for (final field in ['title', 'status_label', 'why_now', 'uncertainty']) {
      check(brief[field] as String, 'brief.$field');
    }
    final facts = brief['facts'] as List;
    for (var i = 0; i < facts.length; i++) {
      check(facts[i]['text'] as String, 'brief.facts[$i].text');
    }
    final steps = brief['next_steps'] as List;
    for (var i = 0; i < steps.length; i++) {
      for (final field in ['title', 'detail']) {
        check(steps[i][field] as String, 'brief.next_steps[$i].$field');
      }
    }
    // Host-derived text repeats title/facts; quotes remain exact source data.
  } else {
    check(item['text'] as String, 'text');
  }
}

/// Profile entry categories: `about` plus the appended item sections.
final profileEntryCategories = profileSectionLabels.keys.toSet();

/// Structured items a `work`, `interests` or `keywords` profile entry may
/// carry, in the display-contract shape (`{title, text}`, `{label, detail}`,
/// `{text}`) with optional `id`, `added_at` and `refs`. Between compactions a
/// section may hold up to [profileStoredCap] items; only the newest within the
/// display cap are shown.
bool validProfileItems(String key, Object? items) {
  bool bounded(Object? value, int min, int max) =>
      value is String && value.trim().length >= min && value.length <= max;
  bool extra(Map item) =>
      (!item.containsKey('id') || bounded(item['id'], 1, 128)) &&
      (!item.containsKey('added_at') ||
          item['added_at'] is String &&
              DateTime.tryParse(item['added_at'] as String) != null) &&
      (!item.containsKey('refs') ||
          item['refs'] is List &&
              (item['refs'] as List).isNotEmpty &&
              (item['refs'] as List).every((ref) => ref is String));
  const common = {'id', 'added_at', 'refs'};
  if (items is! List || items.length > profileStoredCap) return false;
  return switch (key) {
    'work' => items.every(
      (item) =>
          item is Map &&
          item.keys.every({...common, 'title', 'text'}.contains) &&
          bounded(item['title'], 1, 80) &&
          bounded(item['text'], 0, 500) &&
          extra(item),
    ),
    'interests' => items.every(
      (item) =>
          item is Map &&
          item.keys.every({...common, 'label', 'detail'}.contains) &&
          bounded(item['label'], 1, 24) &&
          (!item.containsKey('detail') || bounded(item['detail'], 0, 120)) &&
          extra(item),
    ),
    'keywords' => items.every(
      (item) =>
          item is Map &&
          item.keys.every({...common, 'text'}.contains) &&
          bounded(item['text'], 2, 24) &&
          extra(item),
    ),
    _ => false,
  };
}

/// Shared pre-write validation for the writer and persisted projection.
void validateProfileEntries(
  dynamic entries,
  Map<dynamic, dynamic> originals, {
  int maxEntries = 100,
  List<String> knownText = const [],
}) {
  final evidence = originals.keys.toSet();
  if (entries is! List || entries.length > maxEntries) {
    throw StateError('invalid_projection');
  }
  final keys = <String>{};
  for (var index = 0; index < entries.length; index++) {
    final item = entries[index];
    Never reject(String reason, String field) => throw ProfileValidationFailure(
      'ungrounded_projection',
      {'reason': reason, 'path': 'entries[$index]$field'},
    );
    if (item is! Map ||
        item.keys.toSet().difference({
          'key',
          'text',
          'evidence_ids',
          'kind',
          'observed_at',
          'brief',
          'time',
          'policy_revision',
          'items',
        }).isNotEmpty) {
      reject('entry_schema', '');
    }
    if (item['key'] is! String) {
      reject('entry_key_type', '.key');
    }
    if (!RegExp(r'^[A-Za-z0-9_-]{1,100}$').hasMatch(item['key'])) {
      reject('entry_key_format', '.key');
    }
    if (!keys.add(item['key'])) {
      reject('entry_key_duplicate', '.key');
    }
    if (item['text'] is! String) {
      reject('entry_text_type', '.text');
    }
    if ((item['text'] as String).trim().isEmpty) {
      reject('entry_text_empty', '.text');
    }
    if ((item['text'] as String).length > 4000) {
      reject('entry_text_too_long', '.text');
    }
    if (item['evidence_ids'] is! List) {
      reject('evidence_ids_type', '.evidence_ids');
    }
    final evidenceIds = item['evidence_ids'] as List;
    if (evidenceIds.isEmpty) {
      reject('evidence_ids_empty', '.evidence_ids');
    }
    for (var i = 0; i < evidenceIds.length; i++) {
      if (!evidence.contains(evidenceIds[i])) {
        reject('evidence_id_unknown', '.evidence_ids[$i]');
      }
    }
    final kind = item['kind'] ?? 'profile';
    if (!['profile', 'timeline', 'todo_candidate'].contains(kind)) {
      throw StateError('invalid_projection_kind');
    }
    if ((item.containsKey('policy_revision') &&
            (kind != 'timeline' || item['policy_revision'] is! int)) ||
        (item.containsKey('time') &&
            (kind != 'timeline' || item['time'] is! Map))) {
      reject('entry_schema', '');
    }
    final time = item['time'];
    if (time is Map) {
      const dates = {
        'anchor_date',
        'occurred_on',
        'started_on',
        'due_on',
        'scheduled_on',
        'last_reported_on',
        'evidence_from',
        'evidence_to',
        'as_of',
      };
      bool validDate(dynamic value) {
        if (value == null) return true;
        if (value is! String ||
            !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) {
          return false;
        }
        final parsed = DateTime.tryParse('${value}T00:00:00Z');
        return parsed != null &&
            parsed.toIso8601String().substring(0, 10) == value;
      }

      if (time.length != dates.length + 2 ||
          !time.keys.every({...dates, 'kind', 'anchor_basis'}.contains) ||
          !const {
            'event',
            'ongoing',
            'deadline',
            'scheduled',
            'synthesis',
            'unknown',
          }.contains(time['kind']) ||
          !const {
            'occurred',
            'deadline',
            'scheduled',
            'reported',
            'unknown',
          }.contains(time['anchor_basis']) ||
          time['as_of'] == null ||
          !dates.every((field) => validDate(time[field]))) {
        reject('invalid_time', '.time');
      }
    }
    if (kind == 'profile' && !profileEntryCategories.contains(item['key'])) {
      throw ProfileValidationFailure('invalid_profile_category', {
        'path': 'entries[$index].key',
        'allowed_values': profileEntryCategories.toList(),
      });
    }
    if (item.containsKey('items')) {
      final valid =
          kind == 'profile' &&
          validProfileItems(item['key'] as String, item['items']);
      if (!valid) reject('entry_items', '.items');
      // Every item cites the entry's own evidence, at least one message by
      // the user among it.
      for (final (position, entry) in (item['items'] as List).indexed) {
        final refs = (entry as Map)['refs'];
        if (refs is! List) continue;
        if (!refs.every(evidenceIds.contains) ||
            !refs.any((id) => originals[id]?['relation'] == 'self')) {
          reject('entry_item_refs', '.items[$position].refs');
        }
      }
    }
    if (item.containsKey('brief')) {
      if (kind != 'timeline') throw StateError('invalid_projection_kind');
      final brief = normalizeTimelineBrief(
        item['brief'],
        item['evidence_ids'] as List,
        Map<String, dynamic>.from(originals),
        path: 'entries[$index].brief',
      );
      if (item['text'] != timelineBriefText(brief)) {
        reject('brief_text_mismatch', '.text');
      }
      if (brief.containsKey('temporal')) {
        if (time is! Map || time['as_of'] is! String) {
          reject('invalid_temporal', '.brief.temporal');
        }
        final resolved = resolveTimelineTime(brief['temporal'], [
          for (final id in evidenceIds)
            {
              ...Map<String, dynamic>.from(originals[id] as Map),
              'evidence_id': id,
              'local_date':
                  originals[id]['local_date'] ??
                  DateTime.fromMillisecondsSinceEpoch(
                    originals[id]['created_at'] as int,
                  ).toIso8601String().substring(0, 10),
            },
        ], localDate: time['as_of'] as String);
        if (resolved == null ||
            lifeFingerprint(resolved) != lifeFingerprint(time)) {
          reject('invalid_temporal', '.brief.temporal');
        }
      }
      item['brief'] = brief;
    }
    final refs = (item['evidence_ids'] as List).map((id) => originals[id]!);
    // Context from others may accompany a profile entry; at least one cited
    // message must be the user's own. A todo is the user's own commitment:
    // every message it cites is the user's.
    if (kind == 'profile' && !refs.any((e) => e['relation'] == 'self') ||
        kind == 'todo_candidate' &&
            !refs.every((e) => e['relation'] == 'self')) {
      final invalid = (item['evidence_ids'] as List)
          .where((id) => originals[id]!['relation'] != 'self')
          .toList();
      throw ProfileValidationFailure('profile_requires_self_evidence', {
        'path': 'entries[$index].evidence_ids',
        'entry_kind': kind,
        'entry_key': item['key'],
        'invalid_reference_count': invalid.length,
        'invalid_references': [
          for (final id in invalid.take(120))
            {
              'evidence_id': id,
              'relation':
                  const {
                    'participant',
                    'addressed',
                    'app',
                  }.contains(originals[id]!['relation'])
                  ? originals[id]!['relation']
                  : 'unknown',
            },
        ],
        'allowed_values': originals.entries
            .where((e) => e.value['relation'] == 'self')
            .map((e) => e.key)
            .take(120)
            .toList(),
      });
    }
    _validateDisplayQuality(item, index, originals, knownText);
    if (kind == 'todo_candidate' && (item['text'] as String).length > 200) {
      reject('todo_text_too_long', '.text');
    }
    if (kind == 'timeline' || kind == 'todo_candidate') {
      final date = item['observed_at'] is String
          ? DateTime.tryParse(item['observed_at'])
          : null;
      if (date == null ||
          !refs.any((e) => e['created_at'] == date.millisecondsSinceEpoch)) {
        throw StateError('timeline_time_not_grounded');
      }
    } else if (item['observed_at'] != null) {
      throw StateError('invalid_profile_time');
    }
  }
}

class ProfileRepository {
  ProfileRepository(
    this.persistence,
    this.publication,
    this.sources, {
    this.legacyCorrections,
    List<EvidenceSource>? localSources,
  }) : hub = EvidenceHub(sources, ownSources: localSources);

  /// Feishu and the sources on this phone, read through one place.
  final EvidenceHub hub;

  /// Storage of the removed manual profile corrections
  /// (`nova.profile.corrections.v1`). [open] clears it; its content is never
  /// read, so a corrupt value cannot fail a profile read.
  final LifePersistence? legacyCorrections;

  /// The Space owns a result. The Feishu account is part of the scope only
  /// while one is bound, so a profile built from this phone alone has one too.
  String get ownerScope => '${publication.spaceId}|${sources.identity}';

  /// Stored entries the current owner may see. Entries that cite Feishu
  /// belong to the account they were written under; entries that cite only
  /// this phone's own sources belong to the Space.
  static List<dynamic> _ownedEntries(
    Map<String, dynamic> stored,
    bool foreign,
  ) => [
    for (final entry in stored['entries'] as List)
      if (!foreign ||
          entry is Map &&
              entry['evidence_ids'] is List &&
              (entry['evidence_ids'] as List).every(isLocalEvidence))
        entry,
  ];

  final LifePersistence persistence;
  final LocalPublicationContext publication;
  final SourceStore sources;
  Map<String, dynamic>? _value;
  int _revision = 0;
  int get revision => _revision;
  void _replace(Map<String, dynamic>? next) {
    if (identical(_value, next)) return;
    _value = next;
    _revision++;
  }

  Future<void> _tail = Future.value();

  /// The last [value] and [displayValue], with what they were derived from.
  /// Both are read many times per frame (every page, every header) and
  /// recomputing them fingerprints every cited original, so they are kept
  /// until one of their inputs moves.
  _Derived? _valueMemo, _displayMemo;

  /// While computing: the earliest moment a cited Feishu original expires,
  /// after which the result would differ.
  int? _expiryFloor;

  void _noteExpiry(Iterable<Map> originals) {
    for (final original in originals) {
      if (isLocalEvidence(original['evidence_id'])) continue;
      final at = sourceAccessExpiry(original).millisecondsSinceEpoch;
      final floor = _expiryFloor;
      if (floor == null || at < floor) _expiryFloor = at;
    }
  }

  /// This phone's own originals behind [ids], as compared text: they live
  /// in stores with no change signal of their own, so they are read and
  /// compared each time (a handful, unlike the Feishu messages).
  Object _localDigest(Iterable<Object?> ids) {
    final local = {
      for (final id in ids)
        if (isLocalEvidence(id)) id,
    };
    if (local.isEmpty) return '';
    try {
      return jsonEncode(hub.byIds(local, feishuAllowed: false));
    } catch (_) {
      // Not plain JSON: never equal, so nothing is kept.
      return Object();
    }
  }

  static Iterable<Object?> _citedIds(Map<String, dynamic>? stored) sync* {
    for (final entry in stored?['entries'] as List? ?? const []) {
      if (entry is Map && entry['evidence_ids'] is List) {
        yield* entry['evidence_ids'] as List;
      }
    }
  }

  /// The current turn of the event loop: one build reads [value] several
  /// times, and nothing this phone stores can change in between.
  Object get _turn => _currentTurn ??= () {
    scheduleMicrotask(() => _currentTurn = null);
    return Object();
  }();
  Object? _currentTurn;

  /// A kept result while [key] (cheap to compare) and [local] (this phone's
  /// own originals the result cites, read once a turn) are unchanged and nothing it cites
  /// expired.
  Map<String, dynamic>? _kept(
    _Derived? memo,
    Object key,
    Object Function(Map<String, dynamic>? result) local,
    Map<String, dynamic>? Function() compute,
    void Function(_Derived) keep,
  ) {
    final now = sources.now().millisecondsSinceEpoch;
    final turn = _turn;
    Object? digest;
    if (memo != null &&
        memo.key == key &&
        (memo.validUntil == null || now < memo.validUntil!)) {
      if (identical(memo.turn, turn)) return memo.value;
      digest = local(memo.value);
      if (digest == memo.local) {
        keep((
          key: key,
          local: digest,
          value: memo.value,
          validUntil: memo.validUntil,
          turn: turn,
        ));
        return memo.value;
      }
    }
    final outer = _expiryFloor;
    _expiryFloor = null;
    try {
      // Shared by every reader from now on, so nobody may change it.
      final result = _frozen(compute());
      keep((
        key: key,
        // The local originals the result actually cites.
        local: local(result),
        value: result,
        validUntil: _expiryFloor,
        turn: turn,
      ));
      return result;
    } finally {
      final inner = _expiryFloor;
      _expiryFloor = outer == null || (inner != null && inner < outer)
          ? inner
          : outer;
    }
  }

  static Map<String, dynamic>? _frozen(Map<String, dynamic>? result) {
    Object? freeze(Object? item) => switch (item) {
      Map() => Map<String, dynamic>.unmodifiable({
        for (final entry in item.entries)
          entry.key as String: freeze(entry.value),
      }),
      List() => List<dynamic>.unmodifiable(item.map(freeze)),
      _ => item,
    };
    return result == null ? null : freeze(result) as Map<String, dynamic>;
  }

  /// The stored result as this phone may show it now. Kept between reads
  /// and shared by every reader, so it is read-only all the way down.
  Map<String, dynamic>? get value {
    final stored = _value;
    return _kept(
      _valueMemo,
      (
        stored,
        // Read only once it can publish: before that they are unset.
        publication.canPublish
            ? (publication.spaceId, publication.deviceId)
            : null,
        sources.contentToken,
      ),
      (_) => _localDigest(_citedIds(stored)),
      _computeValue,
      (memo) => _valueMemo = memo,
    );
  }

  Map<String, dynamic>? _computeValue() {
    final current = _value;
    if (!publication.canPublish ||
        current == null ||
        current['space_id'] != publication.spaceId ||
        current['publisher_device_id'] != publication.deviceId) {
      return null;
    }
    final historicalSnapshot =
        const {1, 2}.contains(current['history_schema']) &&
        current['evidence_fingerprints'] is Map;
    final foreign =
        historicalSnapshot && current['source_identity'] != sources.identity;
    if (foreign && _ownedEntries(current, true).isEmpty) return null;
    if (historicalSnapshot) {
      // Checked per entry below.
    } else if (current['source_revision'] != sources.revision ||
        current['consent_revision'] != sources.processingRevision) {
      // Legacy output cannot be assigned an identity or original content digest
      // retroactively after its original generation fence has changed.
      return null;
    }
    var evidenceAllowed = true;
    if (historicalSnapshot) {
      final provider = current['processing_provider'];
      if (provider is String) {
        try {
          sources.validateProcessing(
            provider,
            'profile',
            sources.processingRevision,
          );
        } catch (_) {
          evidenceAllowed = false;
        }
      } else {
        evidenceAllowed =
            current['consent_revision'] == sources.processingRevision;
      }
    }
    final ownedEntries = _ownedEntries(current, foreign);
    final trustedEntries = ownedEntries.where(_trustedTimeline).toList();
    final refs = trustedEntries
        .expand((entry) => entry['evidence_ids'] as List)
        .toSet();
    // Consent gates Feishu originals only; what the user keeps on this phone
    // is theirs to read.
    final originals = {
      for (final m in hub.byIds(refs, feishuAllowed: evidenceAllowed))
        if (m['status'] == 'available') m['evidence_id']: m,
    };
    _noteExpiry(originals.values);
    final available = refs
        .where(
          (id) =>
              originals.containsKey(id) &&
              (!historicalSnapshot ||
                  _verifiedEvidence(
                    current['history_schema'] as int,
                    current['evidence_fingerprints'][id],
                    originals[id]!,
                  )),
        )
        .toList();
    if (!historicalSnapshot && available.length != refs.length) return null;
    final result = copyJson(current);
    final availableNow = available.toSet();
    // A card the host wrote for a record that is gone or changed goes with it.
    final hostKeys = {...current['host_keys'] as List? ?? const []};
    result['entries'] = [
      for (final entry in _ownedEntries(result, foreign))
        if (!(hostKeys.contains(entry['key']) &&
            !(entry['evidence_ids'] as List).every(availableNow.contains)))
          entry,
    ];
    result['available_evidence_ids'] = available;
    result['historical'] =
        (current['preserved_history'] as int? ?? 0) > 0 ||
        current['source_revision'] != sources.revision ||
        current['consent_revision'] != sources.processingRevision ||
        available.length != refs.length;
    result['entries'] = (result['entries'] as List)
        .where(_trustedTimeline)
        .toList();
    // Per card: carried over from an earlier run, or citing an original that
    // is no longer verifiable. Other cards of the same result stay current.
    // A snapshot from before `preserved_keys` only counts its carried-over
    // cards; which ones is unknown, so all of its cards read as historical.
    final legacyPreserved =
        current['preserved_keys'] is! List &&
        (current['preserved_history'] as int? ?? 0) > 0;
    final preservedKeys = {...current['preserved_keys'] as List? ?? const []};
    final availableSet = available.toSet();
    result['historical_keys'] = [
      for (final entry in result['entries'] as List)
        if (entry['kind'] == 'timeline' &&
            (legacyPreserved ||
                preservedKeys.contains(entry['key']) ||
                !(entry['evidence_ids'] as List).every(availableSet.contains)))
          entry['key'],
    ];
    return _withoutSuppressed(result, suppressedNames);
  }

  /// What the Timeline and profile pages show (space-source-sync §3.3): this
  /// phone's own result while it does the work ([ownsHere], or the user let
  /// it update too: [runHere]); otherwise the owner computer's `derived`
  /// results in the same shape, marked `read_only`. Without those, the own
  /// result again.
  Map<String, dynamic>? displayValue({
    DerivedResults? derived,
    String? ownerDevice,
    String? ownerName,
    bool ownsHere = true,
    bool runHere = false,
  }) {
    final own = value;
    if (own != null && (ownsHere || runHere)) return own;
    if (derived == null || ownerDevice == null) return own;
    return _kept(
          _displayMemo,
          (
            own,
            derived,
            derived.revision,
            ownerDevice,
            ownerName,
            _value,
            sources.contentToken,
          ),
          // Every local original the shown result cites, cards and
          // profile items alike.
          (result) => _localDigest(_citedIds(result)),
          () => _derivedValue(derived, ownerDevice, ownerName),
          (memo) => _displayMemo = memo,
        ) ??
        own;
  }

  Map<String, dynamic>? _derivedValue(
    DerivedResults derived,
    String owner,
    String? ownerName,
  ) {
    final timeline = derived.timelineOf(owner);
    final profile = derived.profileOf(owner);
    if (timeline == null && profile == null) return null;
    // Phone ids as given; Feishu messages by the ids this phone stores them
    // under. Refs the phone cannot open simply show nothing.
    List<String> refsOf(Map item) => {
      ...(item['refs'] as List? ?? const []).whereType<String>(),
      ...sources.evidenceIdsByMessageIds(
        item['feishu_refs'] as List? ?? const [],
      ),
    }.toList();
    final entries = <Map<String, dynamic>>[];
    for (final raw in (timeline?['cards'] as List? ?? const [])) {
      final Map<String, dynamic> card;
      try {
        card = parseTimelineCardContract(raw['card']);
      } on FormatException {
        continue;
      }
      final brief = <String, dynamic>{
        for (final key in [
          'kind',
          'category',
          'title',
          'status_label',
          'why_now',
          'next_steps',
          'uncertainty',
          'people',
          'actions',
          'question',
          'closing',
        ])
          if (card.containsKey(key)) key: card[key],
        // D13: no quote crosses; the source dialog shows what is here.
        'facts': [
          for (final fact in card['facts'] as List)
            {...fact as Map<String, dynamic>}..remove('quote'),
        ],
      };
      entries.add({
        'key': raw['card_id'],
        'kind': 'timeline',
        'policy_revision': 2,
        'text': timelineBriefText(brief),
        'evidence_ids': refsOf(raw as Map),
        'observed_at': card['observed_at'],
        'time': card['time'],
        'brief': brief,
      });
    }
    if (profile?['profile'] case final Map about) {
      try {
        parseProfileContract(about);
        final aboutText = '${about['about'] ?? ''}'.trim();
        if (aboutText.isNotEmpty) {
          entries.add({
            'key': 'about',
            'kind': 'profile',
            'text': aboutText,
            'evidence_ids': const <String>[],
          });
        }
        for (final (section, fields) in const [
          ('work', ['title', 'text']),
          ('interests', ['label', 'detail']),
          ('keywords', ['text']),
        ]) {
          final rawItems = section == 'interests'
              ? about['interest_items'] ?? about['interests']
              : about[section];
          final items = [
            for (final item in rawItems is List ? rawItems : const [])
              if (item is Map)
                <String, dynamic>{
                  for (final field in [...fields, 'id', 'added_at'])
                    if (item[field] != null) field: item[field],
                  // Phone ids and Feishu messages, as a card's refs are.
                  if (refsOf(item) case final refs when refs.isNotEmpty)
                    'refs': refs,
                },
          ];
          if (items.isEmpty || !validProfileItems(section, items)) continue;
          entries.add({
            'key': section,
            'kind': 'profile',
            'text': profileSectionText(section, items),
            'evidence_ids': {
              for (final item in items) ...item['refs'] as List? ?? const [],
            }.toList(),
            'items': items,
          });
        }
      } on FormatException {
        // A profile that breaks the contract is not shown; the cards are.
      }
    }
    final refs = {
      for (final entry in entries) ...entry['evidence_ids'] as List,
    };
    final originals = [
      for (final m in hub.byIds(refs))
        if (m['status'] == 'available') m,
    ];
    _noteExpiry(originals);
    final available = [for (final m in originals) m['evidence_id']];
    final at = derived.updatedAt(owner);
    return _withoutSuppressed({
      'read_only': true,
      'publisher_device_id': owner,
      'publisher_name': ?ownerName,
      if (at != null) 'generated_at': at.toUtc().toIso8601String(),
      if (timeline?['opening'] case final String opening) 'opening': opening,
      'entries': entries,
      'available_evidence_ids': available,
      'historical': false,
      'historical_keys': const <String>[],
    }, suppressedNames);
  }

  /// Profile text the user asked NearSide to forget, as `section|normalized name`
  /// (the about text for `about`). Hidden on read and never appended again.
  Set<String> get suppressedNames => {
    for (final row in _ownSuppressed)
      if (row is Map && row['key'] is String && row['text_norm'] is String)
        '${row['key']}|${row['text_norm']}',
  };

  /// What was forgotten belongs to the account it was forgotten under: after
  /// a Feishu account change the earlier account's list is neither shown,
  /// applied nor carried into the next result, even when entries built from
  /// this phone alone keep the stored result visible.
  List<dynamic> get _ownSuppressed =>
      _value != null && _value!['source_identity'] == sources.identity
      ? _value!['suppressed'] as List? ?? const []
      : const [];

  static const maxSuppressed = 500;

  /// What was forgotten, newest first, as (section, normalized name).
  /// Only for the profile [value] shows: another identity's forgotten items
  /// stay out of sight.
  List<({String section, String name})> get suppressedRows => [
    for (final row in (value == null ? const [] : _ownSuppressed).reversed)
      if (row is Map && row['key'] is String && row['text_norm'] is String)
        (section: row['key'] as String, name: row['text_norm'] as String),
  ];

  /// Lets a forgotten item show again; the next generation may write it back.
  Future<void> unsuppress(String section, String name) {
    final result = _tail.then((_) async {
      final current = _value;
      if (current == null || value == null) return;
      final norm = profileEntryKey(name);
      final rows = [
        for (final row in _ownSuppressed)
          if (!(row is Map &&
              row['key'] == section &&
              row['text_norm'] == norm))
            row,
      ];
      final next = {...current, 'suppressed': rows};
      await persistence.write(jsonEncode(next));
      _replace(next);
    });
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  /// Forgets profile items for good: [names] are item names of [section]
  /// (work titles, interest labels, keyword texts) or the about text.
  Future<void> suppress(String section, Iterable<String> names) {
    final result = _tail.then((_) async {
      final current = _value;
      if (current == null || value == null) return;
      final known = suppressedNames;
      final at = sources.now().toUtc().toIso8601String();
      final rows = [
        ..._ownSuppressed,
        for (final name in names.map(profileEntryKey).toSet())
          if (name.isNotEmpty && !known.contains('$section|$name'))
            {'key': section, 'text_norm': name, 'at': at},
      ];
      final next = {
        ...current,
        'suppressed': rows.length > maxSuppressed
            ? rows.sublist(rows.length - maxSuppressed)
            : rows,
      };
      await persistence.write(jsonEncode(next));
      _replace(next);
    });
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  static Map<String, dynamic> _withoutSuppressed(
    Map<String, dynamic> result,
    Set<String> suppressed,
  ) {
    if (suppressed.isEmpty) return result;
    bool hidden(String section, String name) =>
        suppressed.contains('$section|${profileEntryKey(name)}');
    final entries = <dynamic>[];
    for (final entry in result['entries'] as List) {
      if (entry is! Map || (entry['kind'] ?? 'profile') != 'profile') {
        entries.add(entry);
        continue;
      }
      final key = entry['key'];
      if (key is! String) {
        entries.add(entry);
        continue;
      }
      if (entry['items'] is List && profileItemSections.containsKey(key)) {
        final all = (entry['items'] as List).whereType<Map>().toList();
        final kept = [
          for (final item in all)
            if (!hidden(key, profileItemName(key, item)))
              Map<String, dynamic>.from(item),
        ];
        if (kept.length == all.length) {
          entries.add(entry);
        } else if (kept.isNotEmpty) {
          final refs = kept.every((item) => item['refs'] is List)
              ? {for (final item in kept) ...item['refs'] as List}.toList()
              : entry['evidence_ids'];
          entries.add({
            ...entry,
            'items': kept,
            'text': profileSectionText(key, kept),
            'evidence_ids': refs,
          });
        }
        continue;
      }
      if (entry['text'] is String && hidden(key, entry['text'] as String)) {
        continue;
      }
      entries.add(entry);
    }
    return {...result, 'entries': entries};
  }

  /// Whether this device holds a stored projection at all, even when [value]
  /// hides it because it belongs to another Space, device or identity.
  bool get hasStoredResult => _value != null;

  /// Content identity only: author metadata (sender_type, mentions, relation,
  /// reply links) can be enriched later without changing what was said.
  static const _fingerprintFields = {
    'evidence_id',
    'identity',
    'chat_id',
    'message_id',
    'created_at',
    'sender_id',
    'text',
    'status',
  };

  /// What a record said and who said it, as a digest. A run compares the
  /// records it started from against this before anything derived from
  /// them is sent on or published.
  static String evidenceFingerprint(Map original) =>
      _evidenceFingerprint(original);
  static String _evidenceFingerprint(Map original) => lifeFingerprint({
    for (final field in _fingerprintFields) field: original[field],
  });

  static const _metadataFields = {
    'sender_type',
    'mention',
    'mention_ids',
    'parent_id',
    'root_id',
    'thread_id',
    'upper_message_id',
  };

  /// Schema 1 hashed every stored field except fetched_at. Its digest still
  /// verifies a message whose only change is the later metadata enrichment,
  /// by recomputing it as stored then or as stored before enrichment existed.
  static bool _verifiedEvidence(int schema, Object? stored, Map original) {
    if (schema == 2) return stored == _evidenceFingerprint(original);
    String full(Map record) => lifeFingerprint({
      for (final entry in record.entries)
        if (entry.key != 'fetched_at') entry.key: entry.value,
    });
    if (stored == full(original)) return true;
    final self = original['relation'] == 'self';
    final legacy = {
      for (final entry in original.entries)
        if (!_metadataFields.contains(entry.key)) entry.key: entry.value,
      'relation': original['sender_id'] == null
          ? 'unknown'
          : self
          ? 'self'
          : 'participant',
    };
    // Before the re-read, records either lacked the metadata keys (older
    // builds) or carried their unknown defaults (builds with the new ingest).
    return stored == full(legacy) ||
        stored ==
            full({
              ...legacy,
              'sender_type': 'unknown',
              'mention': self ? 'none' : 'unknown',
              'mention_ids': <String>[],
            });
  }

  Future<void> open() {
    final result = _tail.then((_) async {
      final corrections = legacyCorrections;
      if (corrections != null) {
        try {
          final stored = await corrections.read();
          if (stored != null && stored != 'null') {
            await corrections.write('null');
          }
        } catch (_) {
          // Removed feature: its leftover data never blocks the profile.
        }
      }
      final raw = await persistence.read();
      if (raw != null) _replace(jsonDecode(raw) as Map<String, dynamic>?);
      final legacy = _value;
      if (legacy != null && legacy['history_schema'] == null && value != null) {
        // Only the original fences and still-readable references can establish a
        // legacy snapshot's ownership. Do not invent its missing generation time.
        final originals = {
          for (final m in sources.sources.expand(sources.messages))
            if (m['status'] == 'available') m['evidence_id']: m,
        };
        final migrated = {
          ...legacy,
          'source_identity': sources.identity,
          'source_generation': sources.generation,
          'history_schema': 2,
          'evidence_fingerprints': {
            for (final id
                in (legacy['entries'] as List)
                    .expand((e) => e['evidence_ids'] as List)
                    .toSet())
              id: _evidenceFingerprint(originals[id]!),
          },
        };
        await persistence.write(jsonEncode(migrated));
        _replace(migrated);
      }
    });
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  /// A useful published result must not regress when reusing a smaller checkpoint.
  /// History remains visible while a different generation is being prepared.
  void validatePartialCoverage(
    Map<String, int>? coverage, {
    String? generationScope,
  }) {
    final previous = value;
    if (previous == null) return;
    if (generationScope != null &&
        previous['generation_scope'] != generationScope) {
      return;
    }
    final oldCoverage = previous['coverage'];
    final oldVerified = oldCoverage is Map
        ? oldCoverage['validated_observation_records']
        : null;
    final oldOriginals = oldCoverage is Map
        ? oldCoverage['final_original_records']
        : null;
    final verified = coverage?['validated_observation_records'];
    final originals = coverage?['final_original_records'];
    if (previous['partial'] != true ||
        oldVerified is! int ||
        oldOriginals is! int ||
        verified == null ||
        originals == null ||
        verified < oldVerified ||
        (verified == oldVerified && originals < oldOriginals)) {
      throw StateError('profile_result_more_complete');
    }
  }

  Future<Map<String, dynamic>> publish(
    String encoded, {
    required int sourceRevision,
    required int consentRevision,
    required String provider,
    int incompleteBatches = 0,
    bool partial = false,
    Map<String, int>? coverage,
    String? generationScope,
    bool mergeTimelineHistory = false,
    Map<String, String>? timelineInputBasis,
    String? timelineBasisCorrections,
    Map<String, dynamic>? profileState,
    Set<String> invalidatedProfileSections = const {},
    // Whether this run read Feishu. Without it the Feishu consent and
    // revision fences do not apply and no entry may cite a Feishu message.
    bool withFeishu = true,
    // Cards the host wrote itself: added to the stored result, whose run
    // bookkeeping (scope, coverage, partial state) stays as it was.
    bool hostCards = false,
    List<Map<String, dynamic>>? localRecords,
    // Timeline cards published earlier in this run and since taken back:
    // removed, not kept as history.
    Set<String> retractedTimelineKeys = const {},
    // Fingerprints of the records the run read when it started. An entry
    // citing a record that was edited or removed since is never published:
    // its text was written from what the record used to say.
    Map<String, String> expectedFingerprints = const {},
  }) {
    final result = _tail.then((_) async {
      final previous = _value;
      final feishu = withFeishu && !hostCards;
      // The revision the run started from may be behind by now: messages
      // that arrived since are the next round's input. What is published is
      // checked against the originals as they are at this moment.
      void fence() {
        publication.requireCurrent();
        if (!feishu) return;
        sources.validateProcessing(provider, 'profile', consentRevision);
      }

      fence();
      if (partial) {
        validatePartialCoverage(coverage, generationScope: generationScope);
      }
      var entries = jsonDecode(encoded);
      if (!feishu &&
          entries is List &&
          entries.any(
            (entry) =>
                entry is Map &&
                entry['evidence_ids'] is List &&
                !(entry['evidence_ids'] as List).every(isLocalEvidence),
          )) {
        throw StateError('processing_consent_required');
      }
      final evidence = await hub.read(
        provider,
        withFeishu: feishu,
        localRecords: localRecords,
      );
      fence();
      final originals = {for (final e in evidence) e['evidence_id']: e};
      // Model responses stay capped at 100 per batch. A host-assembled snapshot
      // can contain many independently validated batches.
      if (entries is List && entries.length > 10000) {
        throw StateError('profile_result_capacity');
      }
      final currentRevision = sources.revision;
      if (entries is List && expectedFingerprints.isNotEmpty) {
        for (final entry in entries) {
          if (entry is! Map || entry['evidence_ids'] is! List) continue;
          for (final id in entry['evidence_ids'] as List) {
            final expected = expectedFingerprints[id];
            final original = originals[id];
            if (expected != null &&
                (original == null ||
                    _evidenceFingerprint(original) != expected)) {
              throw StateError('stale_inputs');
            }
          }
        }
      }
      try {
        validateProfileEntries(entries, originals, maxEntries: 10000);
      } on StateError {
        // An original this run read was edited or removed meanwhile.
        if (feishu && currentRevision != sourceRevision) {
          throw StateError('stale_inputs');
        }
        rethrow;
      }
      entries = (entries as List).where(_trustedTimeline).toList();
      if (partial &&
          entries.any((entry) => entry['kind'] == 'todo_candidate')) {
        throw StateError('partial_profile_todo_unsupported');
      }
      final retained = value;
      final noNewContent = entries.isEmpty && retained != null;
      // value gates account/publication ownership; preserve the stored
      // publication itself.
      final oldEntries = retained == null
          ? <dynamic>[]
          : _ownedEntries(
              _value!,
              _value!['source_identity'] != sources.identity,
            );
      final oldHostKeys = {
        if (retained != null) ..._value!['host_keys'] as List? ?? const [],
      };
      final newProfileKeys = entries
          .where((e) => (e['kind'] ?? 'profile') == 'profile')
          .map((e) => e['key'])
          .toSet();
      final hasNewTimeline = entries.any((e) => e['kind'] == 'timeline');
      // A null/omitted profile category or an empty Timeline is not a deletion.
      // Prior suggestions never become current actionable candidates again.
      final newTimelineKeys = entries
          .where((e) => e['kind'] == 'timeline')
          .map((e) => e['key'])
          .toSet();
      final stillVerified = Set<String>.from(
        retained?['available_evidence_ids'] as List? ?? const [],
      );
      final newKeys = entries.map((e) => e['key']).toSet();
      final preserved = oldEntries.where((e) {
        if (!_trustedTimeline(e)) return false;
        // A host card whose record is gone or changed is not carried along.
        if (oldHostKeys.contains(e['key']) &&
            !(e['evidence_ids'] as List).every(stillVerified.contains)) {
          return false;
        }
        // Adding host cards touches nothing else: every other entry stays.
        if (hostCards) return !newKeys.contains(e['key']);
        final kind = e['kind'] ?? 'profile';
        return kind == 'timeline'
            ? !newTimelineKeys.contains(e['key']) &&
                  !retractedTimelineKeys.contains(e['key']) &&
                  (!hasNewTimeline || mergeTimelineHistory || hostCards)
            // A section is replaced only by new content under the same key:
            // a legacy single-text work or interests section stays until
            // structured items for it are published, through empty,
            // partial and Timeline-only publications alike.
            // A section the writer judged invalid this round is removed,
            // not kept as "not produced this round".
            : kind == 'profile' &&
                  profileEntryCategories.contains(e['key']) &&
                  !newProfileKeys.contains(e['key']) &&
                  !invalidatedProfileSections.contains(e['key']);
      }).toList();
      final publishedKeys = entries.map((e) => e['key'] as String).toSet();
      for (var index = 0; index < preserved.length; index++) {
        final entry = preserved[index] as Map;
        var key = entry['key'] as String;
        if (publishedKeys.contains(key)) {
          // Timeline keys are display identifiers; keep fixed profile category
          // keys and current candidate identifiers intact. Hash without the old
          // key so a subsequent publication never grows history prefixes.
          if (entry['kind'] != 'timeline') {
            throw StateError('invalid_projection');
          }
          final basis = Map<String, dynamic>.from(entry)..remove('key');
          final base = 'timeline_history_${lifeFingerprint(basis)}';
          key = base;
          var suffix = 1;
          while (publishedKeys.contains(key)) {
            key = '${base}_${suffix++}';
          }
          preserved[index] = {...entry, 'key': key};
        }
        publishedKeys.add(key);
      }
      final publishedEntries = [...entries, ...preserved];
      if (publishedEntries.length > 10000) {
        throw StateError('profile_result_capacity');
      }
      final oldFingerprints = _value?['evidence_fingerprints'] as Map? ?? {};
      // Preserved evidence that verified under the old schema is re-keyed to
      // the content digest; unverified evidence keeps a digest that can never
      // match again, so it stays historical rather than becoming available.
      final verified = Set<String>.from(
        retained?['available_evidence_ids'] as List? ?? const [],
      );
      final preservedIds = preserved
          .expand((e) => e['evidence_ids'] as List)
          .toSet();
      final reverify = preservedIds.where(verified.contains).toSet();
      final current = {
        if (reverify.isNotEmpty)
          for (final m in hub.byIds(reverify))
            if (m['status'] == 'available') m['evidence_id']: m,
      };
      final fingerprints = {
        for (final id in preservedIds)
          if (current.containsKey(id))
            id: _evidenceFingerprint(current[id]!)
          else if (oldFingerprints.containsKey(id))
            id: oldFingerprints[id],
        for (final id
            in entries.expand((e) => e['evidence_ids'] as List).toSet())
          id: _evidenceFingerprint(originals[id]!),
      };
      final next = {
        'version': 1,
        'space_id': publication.spaceId,
        'publisher_device_id': publication.deviceId,
        'revision': (_value?['revision'] as int? ?? 0) + 1,
        'generated_at': noNewContent
            ? _value!['generated_at']
            : sources.now().toUtc().toIso8601String(),
        'processing_provider': provider,
        'source_identity': sources.identity,
        'source_generation': sources.generation,
        'history_schema': 2,
        'evidence_fingerprints': fingerprints,
        if (timelineInputBasis != null) ...{
          'timeline_input_basis': Map<String, String>.from(timelineInputBasis),
          'timeline_basis_corrections': timelineBasisCorrections,
        } else if (retained?['processing_provider'] == provider &&
            retained?['consent_revision'] == consentRevision &&
            retained?['source_generation'] == sources.generation &&
            retained?['timeline_input_basis'] is Map) ...{
          'timeline_input_basis': retained!['timeline_input_basis'],
          'timeline_basis_corrections': retained['timeline_basis_corrections'],
        },
        'source_revision': noNewContent
            ? _value!['source_revision']
            : feishu
            ? currentRevision
            : sourceRevision,
        'consent_revision': noNewContent
            ? _value!['consent_revision']
            : consentRevision,
        'entries': publishedEntries,
        'preserved_history': preserved.length,
        // Timeline cards carried over from an earlier run, by final key.
        // A standing host card is current for as long as its record is.
        'preserved_keys': [
          for (final entry in preserved)
            if ((entry as Map)['kind'] == 'timeline' &&
                !oldHostKeys.contains(entry['key']))
              entry['key'],
        ],
        'incomplete_batches': incompleteBatches,
        'partial': partial,
        'generation_scope': ?generationScope,
        if (coverage != null) 'coverage': Map<String, int>.from(coverage),
        // Host cards still standing: this publication's own, and earlier ones
        // no model card has taken over.
        'host_keys': [
          for (final entry in publishedEntries)
            if ((entry as Map)['kind'] == 'timeline' &&
                (hostCards && newTimelineKeys.contains(entry['key']) ||
                    oldHostKeys.contains(entry['key']) &&
                        !newTimelineKeys.contains(entry['key'])))
              entry['key'],
        ],
        // Append/compaction bookkeeping; kept across timeline-only updates.
        if (profileState != null)
          'profile_state': copyJson(profileState)
        else if (_value?['profile_state'] is Map)
          'profile_state': _value!['profile_state'],
        // What the user forgot stays forgotten across every publication of
        // the same owner.
        if (retained != null && _ownSuppressed.isNotEmpty)
          'suppressed': _ownSuppressed,
      };
      if (hostCards && retained != null) {
        // Adding host cards is not a run: what the last run recorded stays.
        final kept = publishedEntries.map((entry) => entry['key']).toSet();
        for (final field in const [
          'processing_provider',
          'source_identity',
          'source_generation',
          'source_revision',
          'consent_revision',
          'timeline_input_basis',
          'timeline_basis_corrections',
          'preserved_history',
          'incomplete_batches',
          'partial',
          'generation_scope',
          'coverage',
        ]) {
          if (_value!.containsKey(field)) {
            next[field] = _value![field];
          } else {
            next.remove(field);
          }
        }
        next['preserved_keys'] = [
          for (final key in _value!['preserved_keys'] as List? ?? const [])
            if (kept.contains(key)) key,
        ];
      }
      await persistence.write(jsonEncode(next));
      try {
        fence();
        if (!publication.canPublish) throw StateError('stale_inputs');
      } catch (_) {
        // A failed replacement must not erase the prior committed success.
        await persistence.write(jsonEncode(previous));
        _replace(previous);
        rethrow;
      }
      _replace(next);
      return {'revision': next['revision'], 'entries': publishedEntries.length};
    });
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  /// Adds timeline cards the host wrote from this phone's own records
  /// (see `hostTimelineCards`). They pass the same validation as any other
  /// publication and replace an earlier card with the same key.
  Future<Map<String, dynamic>> publishHostCards(
    List<Map<String, dynamic>> cards, {
    List<Map<String, dynamic>>? localRecords,
  }) => publish(
    jsonEncode(cards),
    sourceRevision: sources.revision,
    consentRevision: sources.processingRevision,
    provider: _value?['processing_provider'] as String? ?? 'host',
    hostCards: true,
    localRecords: localRecords,
  );

  /// Only an explicit user adoption calls this method. The existing Life mutation
  /// owns persistence, synchronization and operation-id deduplication.
  Future<Map<String, dynamic>> adoptTodo(
    String key, {
    required String expectedText,
    required Future<Map<String, dynamic>> Function(Map<String, dynamic>, String)
    mutate,
  }) async {
    final current = value;
    final candidates = current == null
        ? <dynamic>[]
        : current['entries'] as List;
    final matching = candidates.where(
      (e) =>
          e['kind'] == 'todo_candidate' &&
          e['key'] == key &&
          e['text'] == expectedText,
    );
    if (matching.length != 1) throw StateError('stale_todo_candidate');
    final candidate = matching.single as Map;
    final available = (current!['available_evidence_ids'] as List).toSet();
    if (current['historical'] == true ||
        !(candidate['evidence_ids'] as List).every(available.contains)) {
      throw StateError('stale_todo_candidate');
    }
    final operation = lifeFingerprint({
      'kind': 'adopt_feishu_todo',
      'scope': ownerScope,
      'text': candidate['text'],
      'evidence': (candidate['evidence_ids'] as List).cast<String>().toList()
        ..sort(),
    });
    return mutate({
      'op': 'create',
      'kind': 'todo',
      'title': candidate['text'],
    }, operation);
  }

  Future<void> clear() {
    final result = _tail.then((_) async {
      await persistence.write('null');
      _replace(null);
    });
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }
}

/// A result kept with the inputs it came from and when it stops holding.
typedef _Derived = ({
  Object key,
  Object local,
  Map<String, dynamic>? value,
  int? validUntil,
  Object turn,
});
