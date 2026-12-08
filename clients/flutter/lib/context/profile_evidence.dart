import 'dart:convert';
import 'package:flutter/foundation.dart' show compute;
import 'profile_text.dart';
import 'profile_observation_checkpoint.dart';
import 'source_store.dart' show sourceAccessExpiry;

ProfileEvidence _buildProfileEvidence(
  ({
    List<Map<String, dynamic>> originals,
    DateTime? validThrough,
    Duration? timezoneOffset,
    Map<String, String> aliases,
  })
  input,
) => ProfileEvidence(
  input.originals,
  validThrough: input.validThrough,
  timezoneOffset: input.timezoneOffset,
  aliases: input.aliases,
);

/// Short references keep storage identifiers out of model context.
///
/// Model requests carry these aliases, and a stage checkpoint repeats only for
/// the same request: an alias must not move when the window slides or other
/// records come and go. [aliases] is the previous run's [ProfileEvidence.aliases]
/// (`c:<chat>`, `p:<sender>`, `e:<evidence id>` → alias): what this window
/// still holds keeps its alias, and a newcomer takes the next number above
/// every alias the previous run handed out, so a released number is not
/// reused right away. Without it numbering starts at 1 in record order.
class ProfileEvidence {
  /// Where the phone keeps the last run's [aliases] for the next run.
  static const aliasStorageKey = 'nova.profile.aliases.v1';

  /// The saved [aliases]; anything unreadable starts numbering afresh, which
  /// costs one round of stage checkpoints and nothing else.
  static Map<String, String> decodeAliases(String? raw) {
    try {
      final value = raw == null ? null : jsonDecode(raw);
      if (value is Map) {
        return {
          for (final MapEntry(:key, :value) in value.entries)
            if (key is String && value is String) key: value,
        };
      }
    } on FormatException {
      // Starts afresh.
    }
    return const {};
  }

  static Future<ProfileEvidence> build(
    List<Map<String, dynamic>> originals, {
    DateTime? validThrough,
    Duration? timezoneOffset,
    Map<String, String> aliases = const {},
  }) => compute(_buildProfileEvidence, (
    originals: originals,
    validThrough: validThrough,
    timezoneOffset: timezoneOffset,
    aliases: aliases,
  ));
  ProfileEvidence(
    List<Map<String, dynamic>> originals, {
    DateTime? validThrough,
    Duration? timezoneOffset,
    Map<String, String> aliases = const {},
  }) {
    final chats = <String, String>{}, speakers = <String, String>{};
    final last = <String, int>{'c': 0, 'p': 0, 'e': 0};
    final prior = <String, String>{};
    for (final MapEntry(:key, :value) in aliases.entries) {
      final prefix = key.isEmpty ? '' : key[0];
      final match = RegExp(r'^([cpe])([1-9]\d{0,8})$').firstMatch(value);
      if (match == null ||
          match[1] != prefix ||
          key.length < 3 ||
          key[1] != ':') {
        continue;
      }
      prior[key] = value;
      final number = int.parse(match[2]!);
      if (number > last[prefix]!) last[prefix] = number;
    }
    final taken = <String>{};
    String alias(String prefix, String id) {
      final key = '$prefix:$id';
      final kept = prior[key];
      final value = kept != null && taken.add(kept)
          ? kept
          : '$prefix${last[prefix] = last[prefix]! + 1}';
      taken.add(value);
      return this.aliases[key] = value;
    }

    final included = <Map<String, dynamic>>[];
    String body(Map<String, dynamic> item) => (item['text'] as String)
        .replaceAll(RegExp(r'!\[[^\]]*\]\([^)]*\)'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final others = <String, int>{};
    for (final item in originals.where(
      (e) => const {'participant', 'addressed', 'app'}.contains(e['relation']),
    )) {
      final text = body(item), time = item['created_at'] as int;
      if (text.length >= 120 &&
          (others[text] == null || time < others[text]!)) {
        others[text] = time;
      }
    }
    for (final item in originals) {
      DateTime? pendingExpiry;
      final prior = others[body(item)];
      if (item['relation'] == 'self' &&
          prior != null &&
          prior <= (item['created_at'] as int)) {
        copiedCount++;
        continue;
      }
      final safeText = profileSafeText(item['text'] as String);
      if (safeText.replaceAll('[redacted]', '').trim().isEmpty) {
        emptyOrRedactedCount++;
        continue;
      }
      // What the user keeps on this phone has no access deadline.
      if (item['no_expiry'] != true) {
        final expiry = sourceAccessExpiry(item);
        if (validThrough != null && !expiry.isAfter(validThrough)) {
          expiringCount++;
          continue;
        }
        if (_expiresAt == null || expiry.isBefore(_expiresAt!)) {
          _expiresAt = expiry;
        }
        pendingExpiry = expiry;
      }
      final ref = alias('e', item['evidence_id'] as String);
      if (pendingExpiry != null) _expiry[ref] = pendingExpiry;
      _ids[ref] = item['evidence_id'] as String;
      included.add(item);
      final sender = item['sender_id'] as String?;
      final self = item['relation'] == 'self';
      final kind = switch (item['sender_type']) {
        'user' => 'person',
        'app' => 'app',
        _ => 'unknown',
      };
      final relation = kind == 'app'
          ? 'app'
          : self
          ? 'self'
          : item['mention'] == 'direct'
          ? 'addressed'
          : sender != null && sender.isNotEmpty
          ? 'participant'
          : 'unknown';
      final created = DateTime.fromMillisecondsSinceEpoch(
        item['created_at'] as int,
        isUtc: true,
      );
      final local = timezoneOffset == null
          ? created.toLocal()
          : created.add(timezoneOffset);
      records.add({
        'evidence_id': ref,
        'chat': chats.putIfAbsent(
          item['chat_id'] as String,
          () => alias('c', item['chat_id'] as String),
        ),
        'author': {
          'key': self
              ? 'self'
              : sender == null || sender.isEmpty
              ? 'unknown'
              : speakers.putIfAbsent(sender, () => alias('p', sender)),
          'kind': kind,
          'is_user': kind != 'app' && relation == 'self',
        },
        'relation': relation,
        'links': <String, String>{},
        if (item['mention'] == 'direct') 'mentions_user': true,
        'created_at': created.toIso8601String(),
        // A record standing for a whole day names that day itself.
        'local_date': item['local_date'] is String
            ? item['local_date']
            : local.toIso8601String().substring(0, 10),
        'text': safeText,
      });
    }
    final messageRefs = <String, String>{
      for (var i = 0; i < included.length; i++)
        if (included[i]['message_id'] is String)
          included[i]['message_id'] as String:
              records[i]['evidence_id'] as String,
    };
    const linkFields = {
      'parent_id': 'parent',
      'root_id': 'root',
      'upper_message_id': 'forwarded_in',
    };
    for (var i = 0; i < included.length; i++) {
      final item = included[i], record = records[i];
      record['links'] = {
        for (final entry in linkFields.entries)
          if (item[entry.key] is String &&
              (item[entry.key] as String).isNotEmpty)
            entry.value: messageRefs[item[entry.key]] ?? 'outside_window',
      };
      timelineEvidenceDigests[item['evidence_id']
          as String] = ProfileObservationCheckpoint.digest({
        'text': record['text'],
        'status': item['status'],
        'chat': item['chat_id'],
        'author': {...record['author'] as Map, 'key': item['sender_id']},
        'relation': record['relation'],
        'mentions_user': record['mentions_user'],
        'links': {
          for (final entry in linkFields.entries)
            if (item[entry.key] is String &&
                (item[entry.key] as String).isNotEmpty)
              entry.value: messageRefs.containsKey(item[entry.key])
                  ? item[entry.key]
                  : 'outside_window',
        },
        'created_at': record['created_at'],
        'local_date': record['local_date'],
      });
      _checkpointRecords[record['evidence_id'] as String] = {
        ...record,
        'evidence_id': item['evidence_id'],
        'chat': item['chat_id'],
        'author': {...record['author'] as Map, 'key': item['sender_id']},
        'links': {
          for (final entry in linkFields.entries)
            if (item[entry.key] is String &&
                (item[entry.key] as String).isNotEmpty)
              entry.value: item[entry.key],
        },
        'source_digest': ProfileObservationCheckpoint.digest({
          'text': item['text'],
          'status': item['status'],
          for (final field in [
            'sender_type',
            'mention',
            'mention_ids',
            'thread_id',
          ])
            field: item[field],
        }),
      };
    }
    checkpointDigest = ProfileObservationCheckpoint.digest({
      'mapping': _ids,
      'records': records,
    });
  }
  final records = <Map<String, dynamic>>[];

  /// The aliases this run handed out, for the next run's `aliases`.
  final aliases = <String, String>{};
  final timelineEvidenceDigests = <String, String>{};
  int expiringCount = 0, copiedCount = 0, emptyOrRedactedCount = 0;
  final _ids = <String, String>{};
  final _checkpointRecords = <String, Map<String, dynamic>>{};
  List<Map<String, dynamic>> checkpointRecords(
    List<Map<String, dynamic>> batch,
  ) => [
    for (final record in batch)
      Map<String, dynamic>.from(_checkpointRecords[record['evidence_id']]!),
  ];
  List<Map<String, dynamic>> checkpointFacts(
    List<Map<String, dynamic>> facts,
  ) => [
    for (final fact in facts)
      {
        ...fact,
        'refs': [for (final ref in fact['refs'] as List) _ids[ref]!],
      },
  ];
  Set<String> restoreCheckpointIds(Set<String> ids) => {
    for (final entry in _ids.entries)
      if (ids.contains(entry.value)) entry.key,
  };

  /// A published card in this run's aliases: its sources and every citation
  /// in its brief, so the card can be handed back unchanged (a withdrawn
  /// revision puts it back) and still pass [restoreCitations]. Null when any
  /// of them is no longer among this run's records.
  Map<String, dynamic>? aliasCard(Map card) {
    final aliases = {for (final entry in _ids.entries) entry.value: entry.key};
    final copy = jsonDecode(jsonEncode(card)) as Map<String, dynamic>;
    final ids = copy['evidence_ids'];
    if (ids is! List || !ids.every(aliases.containsKey)) return null;
    copy['evidence_ids'] = [for (final id in ids) aliases[id]];
    final brief = copy['brief'];
    if (brief is Map) {
      final temporal = brief['temporal'];
      for (final citation in [
        ...(brief['facts'] is List ? brief['facts'] as List : const []),
        ...(temporal is Map && temporal['dates'] is List
            ? temporal['dates'] as List
            : const []),
      ]) {
        if (citation is! Map) return null;
        final alias = aliases[citation['ref']];
        if (alias == null) return null;
        citation['ref'] = alias;
      }
    }
    return copy;
  }

  List<Map<String, dynamic>> restoreCheckpointFacts(
    List<Map<String, dynamic>> facts,
  ) {
    final refs = {for (final entry in _ids.entries) entry.value: entry.key};
    return [
      for (final fact in facts)
        {
          ...fact,
          'refs': [for (final ref in fact['refs'] as List) refs[ref]!],
        },
    ];
  }

  /// Durable ids that are still readable, as this run's local ids; the rest
  /// are left out.
  List<String> localRefs(Iterable<Object?> durable) {
    final local = {for (final entry in _ids.entries) entry.value: entry.key};
    return [for (final ref in durable) ?local[ref]];
  }

  DateTime? _expiresAt;
  DateTime? get expiresAt => _expiresAt;
  final _expiry = <String, DateTime>{};

  /// The earliest access expiry among [refs] (this run's ids): the deadline
  /// of a stage that read them. Null when none of them expires.
  DateTime? expiryOf(Iterable<Object?> refs) {
    DateTime? earliest;
    for (final ref in refs) {
      final expiry = _expiry[ref];
      if (expiry != null && (earliest == null || expiry.isBefore(earliest))) {
        earliest = expiry;
      }
    }
    return earliest;
  }

  late final String checkpointDigest;
  bool expired(DateTime now) =>
      _expiresAt != null && !now.isBefore(_expiresAt!);

  List<Map<String, dynamic>> page(int offset) {
    if (offset < 0 || offset > records.length) {
      throw StateError('invalid_offset');
    }
    final result = <Map<String, dynamic>>[];
    var characters = 0;
    for (final item in records.skip(offset).take(200)) {
      final size = jsonEncode(item).length;
      if (result.isNotEmpty && characters + size > 40000) break;
      result.add(item);
      characters += size;
    }
    return result;
  }

  String restoreCitations(String encoded) {
    final entries = jsonDecode(encoded);
    if (entries is! List) throw StateError('invalid_projection');
    for (final entry in entries) {
      if (entry is! Map || entry['evidence_ids'] is! List) {
        throw StateError('ungrounded_projection');
      }
      final citations = <dynamic>[];
      if (entry['brief'] != null) {
        final brief = entry['brief'];
        if (brief is! Map || brief['facts'] is! List) {
          throw StateError('invalid_projection');
        }
        citations.addAll(brief['facts'] as List);
      }
      // Resolved `time` holds only host-derived dates, never citations.
      final temporal = entry['brief']?['temporal'];
      if (temporal != null) {
        if (temporal is! Map || temporal['dates'] is! List) {
          throw StateError('invalid_projection');
        }
        citations.addAll(temporal['dates'] as List);
      }
      // Profile items cite their own subset of the entry's references.
      for (final item in entry['items'] is List ? entry['items'] as List : []) {
        if (item is! Map || item['refs'] == null) continue;
        if (item['refs'] is! List) throw StateError('invalid_projection');
        item['refs'] = (item['refs'] as List).map((ref) {
          final id = _ids[ref];
          if (id == null) throw StateError('ungrounded_projection');
          return id;
        }).toList();
      }
      for (final citation in citations) {
        if (citation is! Map ||
            !(entry['evidence_ids'] as List).contains(citation['ref'])) {
          throw StateError('ungrounded_projection');
        }
        final id = _ids[citation['ref']];
        if (id == null) throw StateError('ungrounded_projection');
        citation['ref'] = id;
      }
      entry['evidence_ids'] = (entry['evidence_ids'] as List).map((ref) {
        final id = _ids[ref];
        if (id == null) throw StateError('ungrounded_projection');
        return id;
      }).toList();
    }
    return jsonEncode(entries);
  }
}
