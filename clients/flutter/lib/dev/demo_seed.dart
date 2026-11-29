import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';

import '../context/evidence_source.dart';
import '../context/local_publication.dart';
import '../context/profile_entries.dart';
import '../context/profile_repository.dart';
import '../context/secure_persistence.dart';
import '../context/timeline_brief.dart';
import '../context/timeline_time.dart';
import '../conversation/local_conversation_store.dart';
import '../memory/local_memory_store.dart';
import '../persona/profile_remark.dart';
import '../personal/life_reducer.dart';
import '../personal/local_diary.dart' show diaryDay;
import '../personal/local_life.dart';
import '../space/space_storage.dart';

/// Development builds only: turns a demo `seed.json` (relative days, see
/// the private demo packs) into the files (and optional prebuilt diary,
/// profile, timeline and remark) of a fresh standalone Space.
final class DemoSeed {
  const DemoSeed({
    required this.name,
    required this.conversations,
    required this.memory,
    required this.life,
    required this.turns,
    required this.skipped,
    this.diary,
    this.profileEntries,
    this.evidenceFingerprints,
    this.remark,
    this.latestMessageEpochMs,
    this.timelineCount = 0,
    this.diaryCount = 0,
    this.hasObservedMemories = false,
    this.weekdayMismatch,
  });

  static const seededProfileFlag = 'demo-seeded-profile.flag';
  static const seededRemarkFile = 'demo-remark.txt';

  final String name;

  /// File contents, keyed by nothing else: each is written as is.
  final String conversations, memory, life;
  final String? diary, remark;
  final List<Map<String, dynamic>>? profileEntries;
  final Map<String, String>? evidenceFingerprints;
  final int? latestMessageEpochMs;

  /// Messages written, and turns left out because they would lie in the future.
  final int turns, skipped, timelineCount, diaryCount;
  final bool hasObservedMemories;

  /// The weekday the pack was written for, when today is another one.
  final String? weekdayMismatch;

  static const _replyDelay = Duration(seconds: 40);

  static const _weekdays = [
    'monday',
    'tuesday',
    'wednesday',
    'thursday',
    'friday',
    'saturday',
    'sunday',
  ];

  /// Throws [FormatException] naming the first thing wrong with [seed].
  static DemoSeed compile(Map<String, dynamic> seed, DateTime now) {
    final local = now.toLocal();
    DateTime at(Map row, {String key = 'days_ago'}) {
      final days = row[key];
      final clock = row['clock'] ?? '09:00';
      final match = RegExp(r'^(\d{2}):(\d{2})$').firstMatch('$clock');
      final hour = match == null ? -1 : int.parse(match[1]!);
      final minute = match == null ? -1 : int.parse(match[2]!);
      if (days is! int || hour < 0 || hour > 23 || minute < 0 || minute > 59) {
        throw FormatException('bad_time', jsonEncode(row));
      }
      return DateTime(local.year, local.month, local.day + days, hour, minute);
    }

    String iso(DateTime t) => t.toUtc().toIso8601String();
    String date(int days) => DateTime.utc(
      local.year,
      local.month,
      local.day + days,
    ).toIso8601String().substring(0, 10);

    final pack = seed['pack_id'];
    if (pack is! String || pack.isEmpty) {
      throw const FormatException('missing_pack_id');
    }

    // Conversations: one user message and its reply per turn.
    var skipped = 0, turns = 0;
    int? latestMessageEpochMs;
    final userMessages =
        <
          ({
            String convId,
            String isoTime,
            DateTime sent,
            String localDay,
            String text,
            Map<String, dynamic> evidence,
          })
        >[];
    final originalsById = <String, Map<String, dynamic>>{};
    final conversations = <Map<String, dynamic>>[];
    for (final rawChat in (seed['conversations'] as List? ?? const [])) {
      if (rawChat is! Map) throw const FormatException('bad_conversation');
      final id = rawChat['id'] ?? ConversationStore.mainId;
      final rawTurns = rawChat['turns'];
      if (id is! String || id.trim().isEmpty || rawTurns is! List) {
        throw FormatException('bad_conversation', jsonEncode(rawChat));
      }
      if (conversations.any((c) => c['id'] == id)) {
        throw FormatException('duplicate_conversation', id);
      }
      final seen = <DateTime>{};
      final messages = <Map<String, dynamic>>[];
      final rows = rawTurns.cast<Map>().toList()
        ..sort((a, b) => at(a).compareTo(at(b)));
      for (final turn in rows) {
        final sent = at(turn);
        final user = turn['user'], reply = turn['assistant'];
        if (user is! String || reply is! String || user.trim().isEmpty) {
          throw FormatException('bad_turn', jsonEncode(turn));
        }
        if (!seen.add(sent)) {
          // Chat id and time identify a message for the diary's evidence.
          throw FormatException('duplicate_turn_time', jsonEncode(turn));
        }
        if (sent.add(_replyDelay).isAfter(local)) {
          skipped++;
          continue;
        }
        final sentIso = iso(sent);
        final evidence = localEvidenceRecord(
          source: 'chat',
          id: '$id:$sentIso',
          chat: id,
          relation: 'self',
          at: DateTime.parse(sentIso),
          text: user.trim(),
        );
        final evidenceId = evidence['evidence_id'] as String;
        originalsById[evidenceId] = evidence;
        userMessages.add((
          convId: id,
          isoTime: sentIso,
          sent: sent,
          localDay: diaryDay(sent),
          text: user,
          evidence: evidence,
        ));
        if (latestMessageEpochMs == null ||
            sent.millisecondsSinceEpoch > latestMessageEpochMs) {
          latestMessageEpochMs = sent.millisecondsSinceEpoch;
        }
        messages
          ..add({'role': 'user', 'content': user, 'time': sentIso})
          ..add({
            'role': 'assistant',
            'content': reply,
            'time': iso(sent.add(_replyDelay)),
          });
        turns++;
      }
      conversations.add({'id': id, 'backend': 'local', 'messages': messages});
    }
    if (!conversations.any((c) => c['id'] == ConversationStore.mainId)) {
      conversations.insert(0, {
        'id': ConversationStore.mainId,
        'backend': 'local',
        'messages': <dynamic>[],
      });
    }

    String resolveQuoteRef(String quote, String errorId) {
      if (quote.trim().isEmpty) {
        throw FormatException('quote_not_said', errorId);
      }
      for (final msg in userMessages) {
        if (msg.text.contains(quote)) {
          return msg.evidence['evidence_id'] as String;
        }
      }
      throw FormatException('quote_not_said', errorId);
    }

    // Memories: explicit or observed (observed ones bind to their source ref).
    final entries = <Map<String, dynamic>>[];
    final memoryRows = (seed['memories'] as List? ?? const []).cast<Map>();
    var explicitCount = 0, observedCount = 0;
    for (final row in memoryRows) {
      if (entries.any((e) => e['id'] == row['id'])) {
        throw FormatException('duplicate_memory', '${row['id']}');
      }
      final origin = row['origin'];
      if (origin != null && origin != LocalMemoryEntry.observedOrigin) {
        throw FormatException('bad_memory_origin', '${row['id']}');
      }
      if (origin == LocalMemoryEntry.observedOrigin) {
        observedCount++;
      } else {
        explicitCount++;
      }
      if (explicitCount > LocalMemoryStore.explicitLimit ||
          observedCount > LocalMemoryStore.observedLimit) {
        throw const FormatException('too_many_memories');
      }
      final quote = row['quote'];
      if (quote is! String) {
        throw FormatException('quote_not_said', '${row['id']}');
      }
      final source = resolveQuoteRef(quote, '${row['id']}');
      final entry = LocalMemoryEntry(
        id: row['id'] as String,
        kind: row['kind'] as String,
        text: row['text'] as String,
        quote: quote,
        createdAt: at(row),
        origin: origin as String?,
        source: origin == LocalMemoryEntry.observedOrigin ? source : null,
      );
      // Same checks the store applies when it opens the file.
      LocalMemoryEntry.fromJson(entry.toJson());
      entries.add(entry.toJson());
    }

    // Life rows go through the real reducer, then take their seeded times.
    var state = emptyLife();
    final receipts = <String, dynamic>{};
    final lifeRows = (seed['life'] as List? ?? const []).cast<Map>().toList()
      ..sort((a, b) => at(a).compareTo(at(b)));
    for (final (index, row) in lifeRows.indexed) {
      if (row['due_days'] != null && row['due_days'] is! int) {
        throw FormatException('bad_due_days', jsonEncode(row));
      }
      final input = <String, dynamic>{
        'op': 'create',
        'kind': row['kind'],
        'title': row['title'],
        if (row['note'] != null) 'note': row['note'],
        if (row['success_criteria'] != null)
          'success_criteria': row['success_criteria'],
        if (row['due_days'] case final int days) 'due': date(days),
      };
      final operation = 'demo.$pack.life.$index';
      final reduced = reduceLife(state, input, operation);
      final created = iso(at(row));
      final result = Map<String, dynamic>.of(reduced.result)
        ..['created_at'] = created
        ..['updated_at'] = created;
      state = reduced.state;
      for (final item in state[lifeCollection(row['kind'] as String)] as List) {
        if (item['id'] == result['id']) {
          item['created_at'] = created;
          item['updated_at'] = created;
        }
      }
      receipts[operation] = {'hash': lifeFingerprint(input), 'result': result};
    }

    // Optional prebuilt diary entries bound to real seeded user messages.
    String? diaryJson;
    var diaryCount = 0;
    if (seed['diary'] case final List rawDiary) {
      final diaryDays = <String>{};
      final diaryEntries = <Map<String, dynamic>>[];
      for (final row in rawDiary) {
        if (row is! Map ||
            row['days_ago'] is! int ||
            row['text'] is! String ||
            (row['text'] as String).trim().isEmpty) {
          throw FormatException('bad_diary', jsonEncode(row));
        }
        final day = date(row['days_ago'] as int);
        if (!diaryDays.add(day)) {
          throw FormatException('duplicate_diary_day', day);
        }
        final sources = [
          for (final msg in userMessages)
            if (msg.localDay == day) 'message:${msg.convId}:${msg.isoTime}',
        ];
        if (sources.isEmpty) {
          throw FormatException('diary_no_sources', day);
        }
        diaryEntries.add({
          'id': 'demo-$pack-$day',
          'day': day,
          'text': (row['text'] as String).trim(),
          'sources': sources,
        });
      }
      diaryCount = diaryEntries.length;
      diaryJson = jsonEncode({
        'schema_version': 1,
        'entries': diaryEntries,
        'deleted': <dynamic>[],
        'attempts': <String, dynamic>{},
        'state': 'written',
      });
    }

    // Optional prebuilt profile + timeline entries, validated with the real rules.
    List<Map<String, dynamic>>? profileEntries;
    Map<String, String>? evidenceFingerprints;
    var timelineCount = 0;
    final rawProfile = seed['profile'];
    final rawTimeline = seed['timeline'];
    if (rawProfile != null && rawProfile is! Map) {
      throw const FormatException('bad_profile');
    }
    if (rawTimeline != null && rawTimeline is! List) {
      throw const FormatException('bad_timeline');
    }
    if (rawProfile != null || rawTimeline != null) {
      final combined = <Map<String, dynamic>>[];
      if (rawProfile is Map) {
        final about = rawProfile['about'];
        if (about != null) {
          if (about is! Map ||
              about['text'] is! String ||
              (about['text'] as String).trim().isEmpty ||
              about['quotes'] is! List ||
              (about['quotes'] as List).isEmpty) {
            throw const FormatException('bad_profile_about');
          }
          final refs = <String>{
            for (final q in (about['quotes'] as List).cast<String>())
              resolveQuoteRef(q, 'profile.about'),
          }.toList();
          combined.add({
            'key': 'about',
            'kind': 'profile',
            'text': (about['text'] as String).trim(),
            'evidence_ids': refs,
          });
        }
        for (final section in profileItemSections.keys) {
          final rows = rawProfile[section];
          if (rows == null) continue;
          if (rows is! List || rows.isEmpty) {
            throw FormatException('bad_profile_$section');
          }
          final items = <Map<String, dynamic>>[];
          final usedIds = <String>{};
          final sectionRefs = <String>{};
          for (final (pos, item) in rows.indexed) {
            if (item is! Map ||
                item['quotes'] is! List ||
                (item['quotes'] as List).isEmpty) {
              throw FormatException('bad_profile_$section', '$pos');
            }
            final refs = <String>{
              for (final q in (item['quotes'] as List).cast<String>())
                resolveQuoteRef(q, 'profile.$section[$pos]'),
            }.toList();
            sectionRefs.addAll(refs);
            var latest = 0;
            for (final ref in refs) {
              final ms = originalsById[ref]!['created_at'] as int;
              if (ms > latest) latest = ms;
            }
            final addedAt = DateTime.fromMillisecondsSinceEpoch(
              latest,
              isUtc: true,
            ).toIso8601String();
            final name = switch (section) {
              'work' => item['title'],
              'interests' => item['label'],
              _ => item['text'],
            };
            if (name is! String || name.trim().isEmpty) {
              throw FormatException('bad_profile_$section', '$pos');
            }
            var itemId = profileItemBaseId(section, name);
            var suffix = 2;
            while (!usedIds.add(itemId)) {
              itemId = '${profileItemBaseId(section, name)}_${suffix++}';
            }
            items.add(switch (section) {
              'work' => {
                'id': itemId,
                'title': (item['title'] as String).trim(),
                'text': ((item['text'] as String?) ?? '').trim(),
                'added_at': addedAt,
                'refs': refs,
              },
              'interests' => {
                'id': itemId,
                'label': (item['label'] as String).trim(),
                if (item['detail'] is String)
                  'detail': (item['detail'] as String).trim(),
                'added_at': addedAt,
                'refs': refs,
              },
              _ => {
                'id': itemId,
                'text': (item['text'] as String).trim(),
                'added_at': addedAt,
                'refs': refs,
              },
            });
          }
          combined.add({
            'key': section,
            'kind': 'profile',
            'text': profileSectionText(section, items),
            'items': items,
            'evidence_ids': sectionRefs.toList(),
          });
        }
      }

      if (rawTimeline is List) {
        final todayStr = diaryDay(local);
        for (final (index, card) in rawTimeline.indexed) {
          if (card is! Map ||
              card['key'] is! String ||
              card['facts'] is! List ||
              (card['facts'] as List).isEmpty) {
            throw FormatException('bad_timeline', '$index');
          }
          final key = card['key'] as String;
          final resolvedFacts = <Map<String, dynamic>>[];
          final evidenceIds = <String>[];
          final seenEvidence = <String>{};
          void addRef(String ref) {
            if (seenEvidence.add(ref)) evidenceIds.add(ref);
          }

          for (final fact in card['facts'] as List) {
            if (fact is! Map ||
                fact['text'] is! String ||
                fact['quote'] is! String) {
              throw FormatException('bad_timeline_fact', key);
            }
            final quote = fact['quote'] as String;
            final ref = resolveQuoteRef(quote, '$key.facts');
            addRef(ref);
            resolvedFacts.add({
              'text': (fact['text'] as String).trim(),
              'ref': ref,
              'quote': quote,
              if (fact['label'] is String)
                'label': (fact['label'] as String).trim(),
              if (fact['tone'] is String) 'tone': fact['tone'],
            });
          }

          final rawTemporalDates = <Map<String, dynamic>>[];
          for (final d in (card['temporal_dates'] as List? ?? const [])) {
            if (d is! Map ||
                d['role'] is! String ||
                d['days_ago'] is! int ||
                d['quote'] is! String) {
              throw FormatException('bad_timeline_temporal', key);
            }
            final quote = d['quote'] as String;
            final ref = resolveQuoteRef(quote, '$key.temporal');
            addRef(ref);
            rawTemporalDates.add({
              'role': d['role'],
              'date': date(d['days_ago'] as int),
              'ref': ref,
              'quote': quote,
            });
          }

          final citedRecords = [for (final id in evidenceIds) originalsById[id]!];
          final temporalKind = card['temporal_kind'] as String? ?? 'ongoing';
          final groundedTemporal =
              groundTimelineTemporal(
                {'kind': temporalKind, 'dates': rawTemporalDates},
                citedRecords,
                localDate: todayStr,
              ) ??
              {'kind': 'ongoing', 'dates': const <dynamic>[]};
          final resolvedTime = resolveTimelineTime(
            groundedTemporal,
            citedRecords,
            localDate: todayStr,
          );
          if (resolvedTime == null) {
            throw FormatException('bad_timeline_temporal', key);
          }

          final brief = normalizeTimelineBrief(
            {
              'kind': card['kind'],
              'category': card['category'],
              'title': card['title'],
              'status_label': card['status_label'] ?? '',
              'facts': resolvedFacts,
              'why_now': card['why_now'],
              'next_steps': card['next_steps'] ?? const <dynamic>[],
              'uncertainty': card['uncertainty'] ?? '',
              'temporal': groundedTemporal,
            },
            evidenceIds,
            originalsById,
            strict: true,
          );
          var maxCreatedAt = 0;
          for (final rec in citedRecords) {
            final ms = rec['created_at'] as int;
            if (ms > maxCreatedAt) maxCreatedAt = ms;
          }
          combined.add({
            'key': key,
            'kind': 'timeline',
            'policy_revision': timelinePolicyRevision,
            'observed_at': DateTime.fromMillisecondsSinceEpoch(
              maxCreatedAt,
              isUtc: true,
            ).toIso8601String(),
            'text': timelineBriefText(brief),
            'brief': brief,
            'time': resolvedTime,
            'evidence_ids': evidenceIds,
          });
          timelineCount++;
        }
      }

      try {
        validateProfileEntries(combined, originalsById);
      } catch (e) {
        throw FormatException('invalid_profile', '$e');
      }
      profileEntries = combined;
      evidenceFingerprints = {
        for (final entry in combined)
          for (final id in entry['evidence_ids'] as List)
            id as String: ProfileRepository.evidenceFingerprint(
              originalsById[id]!,
            ),
      };
    }

    String? remark;
    if (seed['remark'] != null) {
      if (seed['remark'] is! String) {
        throw const FormatException('bad_remark');
      }
      final trimmed = (seed['remark'] as String).trim();
      if (trimmed.isNotEmpty) {
        if (trimmed.length > profileRemarkMax) {
          throw const FormatException('bad_remark');
        }
        remark = trimmed;
      }
    }

    final today = _weekdays[local.weekday - 1];
    final assumed = seed['assumes_today'];
    return DemoSeed(
      name:
          seed['space_name'] as String? ??
          (seed['language'] == 'en' ? 'Demo EN' : 'Demo ZH'),
      conversations: jsonEncode({
        'schema_version': 1,
        'conversations': conversations,
      }),
      memory: jsonEncode({'schema_version': 1, 'entries': entries}),
      life: jsonEncode({
        'schema_version': 2,
        'state': state,
        'receipts': receipts,
      }),
      diary: diaryJson,
      profileEntries: profileEntries,
      evidenceFingerprints: evidenceFingerprints,
      remark: remark,
      latestMessageEpochMs: latestMessageEpochMs,
      turns: turns,
      skipped: skipped,
      timelineCount: timelineCount,
      diaryCount: diaryCount,
      hasObservedMemories: observedCount > 0,
      weekdayMismatch: assumed is String && assumed != today ? assumed : null,
    );
  }

  /// Builds a stored `ProfileRepository` v2 snapshot bound to [spaceId] and
  /// [deviceId], or null when this seed has no profile or timeline entries.
  Map<String, dynamic>? profileSnapshot({
    required String spaceId,
    required String deviceId,
    required DateTime generatedAt,
  }) {
    final entries = profileEntries;
    final fingerprints = evidenceFingerprints;
    if (entries == null || fingerprints == null) return null;
    return {
      'version': 1,
      'space_id': spaceId,
      'publisher_device_id': deviceId,
      'revision': 1,
      'generated_at': generatedAt.toUtc().toIso8601String(),
      'processing_provider': null,
      'source_identity': null,
      'source_generation': 0,
      'history_schema': 2,
      'evidence_fingerprints': fingerprints,
      'source_revision': 0,
      'consent_revision': 0,
      'entries': entries,
      'preserved_history': 0,
      'preserved_keys': <dynamic>[],
      'incomplete_batches': 0,
      'partial': false,
      'host_keys': <dynamic>[],
    };
  }

  /// Writes the files (and optional keychain/observer state) into [space],
  /// before anything opens it.
  Future<void> writeInto(SpaceRecord space) async {
    final directory = await SpaceStorage.directory(space: space);
    for (final (file, value) in [
      ('local-conversations-v1.json', conversations),
      ('local_memory.json', memory),
      ('local-life-v2.json', life),
      if (diary case final diaryJson?) ('local-diary.json', diaryJson),
      if (remark case final remarkText?) (seededRemarkFile, remarkText),
    ]) {
      await FileLifePersistence(File('${directory.path}/$file')).write(value);
    }

    if (profileEntries != null ||
        (hasObservedMemories && latestMessageEpochMs != null)) {
      await SpaceStorage.runScoped(space, () async {
        if (profileEntries != null) {
          final publication = LocalPublicationContext(
            SecureContextPersistence('nova.local.publication.v1'),
            spaceId: space.id,
          );
          try {
            await publication.open();
            final snapshot = profileSnapshot(
              spaceId: publication.spaceId,
              deviceId: publication.deviceId,
              generatedAt: DateTime.now(),
            )!;
            await SecureContextPersistence(
              'nova.profile.local.v1',
            ).write(jsonEncode(snapshot));
            await FileLifePersistence(
              File('${directory.path}/$seededProfileFlag'),
            ).write('1');
          } finally {
            publication.dispose();
          }
        }
        if (latestMessageEpochMs != null) {
          await SecureContextPersistence('nova.memory.observer.v1').write(
            jsonEncode({
              'schema_version': 1,
              'through': latestMessageEpochMs,
            }),
          );
        }
      });
    }
  }

  /// Removes keychain keys written by [writeInto] when a seeded import fails.
  static Future<void> cleanup(SpaceRecord space) async {
    await SpaceStorage.runScoped(space, () async {
      for (final key in const [
        'nova.local.publication.v1',
        'nova.profile.local.v1',
        'nova.memory.observer.v1',
      ]) {
        try {
          await SecureContextPersistence(key).delete();
        } catch (_) {}
      }
    });
  }
}

/// Lets a page under the Space root open a seeded Space: [open] asks to leave
/// the current one, runs `prepare` for the new record, then adds and selects
/// it. Returns false when the user stayed.
class DemoSeedScope extends InheritedWidget {
  const DemoSeedScope({super.key, required this.open, required super.child});
  final Future<bool> Function(
    SpaceRecord space,
    Future<void> Function() prepare,
  )
  open;

  static DemoSeedScope? read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<DemoSeedScope>();

  @override
  bool updateShouldNotify(DemoSeedScope oldWidget) => false;
}

/// A fresh standalone Space holding [seed]; the scope switches to it.
Future<bool> openDemoSeed(DemoSeedScope scope, DemoSeed seed) {
  final space = SpaceRecord(
    id: newSpaceId(),
    name: seed.name,
    mode: SpaceMode.standalone,
    device: newSpaceId(),
  );
  return scope.open(space, () => seed.writeInto(space));
}
