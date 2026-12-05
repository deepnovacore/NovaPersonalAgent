import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../agent/local_agent.dart';
import '../agent_core/agent_workspace.dart';
import '../agent_core/schedule_repository.dart';
import '../agent_core/schedule_time.dart';
import '../context/evidence_source.dart';
import '../context/local_publication.dart';
import '../context/profile_entries.dart';
import '../context/profile_repository.dart';
import '../context/secure_persistence.dart';
import '../context/timeline_brief.dart';
import '../context/timeline_time.dart';
import '../conversation/local_conversation_store.dart';
import '../memory/local_memory_store.dart';
import '../memory/memory_tool_history.dart' show isLiveOnlyTool;
import '../persona/profile_remark.dart';
import '../persona/user_name.dart';
import '../personal/life_reducer.dart';
import '../personal/local_diary.dart' show DiaryMood, diaryDay;
import '../personal/local_life.dart';
import '../space/space_identity.dart';
import '../space/space_storage.dart';
import '../ui/native_abilities.dart'
    show nativeCalendarSupported, saveNativeCalendar;

final class DemoCalendarEvent {
  const DemoCalendarEvent({
    required this.title,
    required this.start,
    required this.end,
    this.location,
    this.note,
    this.alarmMinutes,
  });

  final String title;
  final DateTime start, end;
  final String? location, note;
  final int? alarmMinutes;
}

final class DemoArtifact {
  const DemoArtifact({
    required this.relativePath,
    required this.bytes,
    required this.modified,
    this.sourceChat,
  });

  final String relativePath;
  final Uint8List bytes;
  final DateTime modified;
  final String? sourceChat;
}

final class DemoSchedule {
  const DemoSchedule({
    required this.id,
    required this.title,
    required this.goal,
    required this.acceptance,
    required this.permission,
    required this.context,
    required this.rule,
    this.lastRun,
  });

  final String id, title, goal, acceptance, permission;
  final Map<String, dynamic> context, rule;
  final ({DateTime at, String summary})? lastRun;
}

class _MemoryPersistence implements LifePersistence {
  String? _value;
  @override
  Future<String?> read() async => _value;
  @override
  Future<void> write(String value) async => _value = value;
}

/// Development builds only: turns a demo `seed.json` (relative days, see
/// the private demo packs) into the files (and optional prebuilt diary,
/// profile, timeline, remark, workspace artifacts and schedules) of a fresh
/// standalone Space.
final class DemoSeed {
  const DemoSeed({
    required this.name,
    required this.conversations,
    required this.memory,
    required this.life,
    required this.turns,
    required this.skipped,
    this.userName,
    this.diary,
    this.profileEntries,
    this.evidenceFingerprints,
    this.remark,
    this.latestMessageEpochMs,
    this.timelineCount = 0,
    this.diaryCount = 0,
    this.hasObservedMemories = false,
    this.artifacts = const [],
    this.schedules = const [],
    this.calendarEvents = const [],
    this.weekdayMismatch,
  });

  static const seededProfileFlag = 'demo-seeded-profile.flag';
  static const seededRemarkFile = 'demo-remark.txt';

  final String name;

  /// What the assistant calls the user in the seeded Space.
  final String? userName;

  /// File contents, keyed by nothing else: each is written as is.
  final String conversations, memory, life;
  final String? diary, remark;
  final List<Map<String, dynamic>>? profileEntries;
  final Map<String, String>? evidenceFingerprints;
  final int? latestMessageEpochMs;
  final List<DemoArtifact> artifacts;
  final List<DemoSchedule> schedules;
  final List<DemoCalendarEvent> calendarEvents;

  /// Messages written, and turns left out because they would lie in the future.
  final int turns, skipped, timelineCount, diaryCount;
  final bool hasObservedMemories;
  int get artifactCount => artifacts.length;
  int get scheduleCount => schedules.length;
  int get calendarEventCount => calendarEvents.length;

  /// The weekday the pack was written for, when today is another one.
  final String? weekdayMismatch;

  static const _replyDelay = Duration(seconds: 40);

  /// The demo's own bound on observed memories; the store has none (§8).
  static const _observedLimit = 50;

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
      for (final (turnIndex, turn) in rows.indexed) {
        final sent = at(turn);
        final user = turn['user'], reply = turn['assistant'];
        if (user is! String || reply is! String || user.trim().isEmpty) {
          throw FormatException('bad_turn', jsonEncode(turn));
        }
        final rawTools = turn['tools'];
        if (rawTools != null && rawTools is! List) {
          throw FormatException('bad_turn_tools', jsonEncode(turn));
        }
        final turnTools = rawTools as List? ?? const [];
        if (turnTools.length > 10) {
          throw FormatException('too_many_turn_tools', id);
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
        messages.add({'role': 'user', 'content': user, 'time': sentIso});
        for (final (toolIndex, rawTool) in turnTools.indexed) {
          if (rawTool is! Map ||
              rawTool['name'] is! String ||
              (rawTool['name'] as String).trim().isEmpty) {
            throw FormatException('bad_turn_tools', jsonEncode(turn));
          }
          final toolName = (rawTool['name'] as String).trim();
          final wireName = toolName.replaceAll('.', '_');
          if (isLiveOnlyTool(toolName) || isLiveOnlyTool(wireName)) {
            throw FormatException('redacted_demo_tool', toolName);
          }
          final rawArgs = rawTool['arguments'];
          if (rawArgs != null && rawArgs is! Map) {
            throw FormatException('bad_turn_tools', toolName);
          }
          final rawStatus = rawTool['status'] ?? 'completed';
          if (rawStatus is! String || rawStatus.trim().isEmpty) {
            throw FormatException('bad_turn_tools', toolName);
          }
          final rawSummary = rawTool['summary'];
          if (rawSummary != null && rawSummary is! String) {
            throw FormatException('bad_turn_tools', toolName);
          }
          final rawData = rawTool['data'];
          if (rawData != null && rawData is! Map) {
            throw FormatException('bad_turn_tools', toolName);
          }
          final rawNarration = rawTool['narration'];
          if (rawNarration != null && rawNarration is! String) {
            throw FormatException('bad_turn_tools', toolName);
          }
          final callId = 'demo_tool_${id}_${turnIndex}_$toolIndex';
          final callTime = sent.add(Duration(seconds: 4 + toolIndex * 3));
          final resultTime = callTime.add(const Duration(seconds: 1));
          final data = <String, dynamic>{
            if (rawData is Map)
              for (final e in rawData.entries) '${e.key}': e.value,
            if (rawSummary is String && rawSummary.trim().isNotEmpty)
              'summary': rawSummary.trim(),
          };
          messages
            ..add({
              'role': 'assistant',
              'content': '',
              if (rawNarration is String && rawNarration.trim().isNotEmpty)
                'reasoning_content': rawNarration.trim(),
              'tool_calls': [
                {
                  'id': callId,
                  'type': 'function',
                  'function': {
                    'name': toolName,
                    'arguments': jsonEncode(
                      rawArgs ?? const <String, dynamic>{},
                    ),
                  },
                },
              ],
              'time': iso(callTime),
            })
            ..add({
              'role': 'tool',
              'tool_call_id': callId,
              'tool_name': toolName,
              'content': jsonEncode({'status': rawStatus.trim(), 'data': data}),
              'time': iso(resultTime),
            });
        }
        messages.add({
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

    // Optional workspace artifacts (HTML anywhere; other files under outputs/).
    final artifacts = <DemoArtifact>[];
    if (seed['artifacts'] != null && seed['artifacts'] is! List) {
      throw const FormatException('bad_artifact');
    }
    final seenArtifacts = <String>{};
    for (final (index, rawArtifact)
        in (seed['artifacts'] as List? ?? const []).indexed) {
      if (rawArtifact is! Map || rawArtifact['path'] is! String) {
        throw FormatException('bad_artifact', '$index');
      }
      var path = (rawArtifact['path'] as String).trim();
      if (path.isEmpty || path.contains('\u0000')) {
        throw FormatException('bad_artifact', path);
      }
      if (path.startsWith('/workspace/')) {
        path = path.substring('/workspace/'.length);
      } else if (path.startsWith('/')) {
        throw FormatException('bad_artifact', path);
      }
      final parts = path.split('/').where((p) => p.isNotEmpty).toList();
      if (parts.isEmpty ||
          parts.contains('.') ||
          parts.contains('..') ||
          parts.first == 'inbox') {
        throw FormatException('bad_artifact', path);
      }
      final relativePath = parts.join('/');
      if (!seenArtifacts.add(relativePath)) {
        throw FormatException('duplicate_artifact', relativePath);
      }
      final dot = parts.last.lastIndexOf('.');
      if (dot < 1) {
        throw FormatException('bad_artifact', relativePath);
      }
      final ext = parts.last.substring(dot + 1).toLowerCase();
      final isHtml = ext == 'html' || ext == 'htm';
      // Counted as a work only when the artifact browser will show it.
      if (!AgentWorkspace.listsExtension(ext)) {
        throw FormatException('artifact_not_listed', relativePath);
      }
      if (!isHtml && parts.first != 'outputs') {
        throw FormatException('artifact_must_be_in_outputs', relativePath);
      }
      final textContent = rawArtifact['content'];
      final base64Content = rawArtifact['content_base64'];
      if ((textContent == null) == (base64Content == null)) {
        throw FormatException('bad_artifact', relativePath);
      }
      final Uint8List bytes;
      if (textContent is String) {
        bytes = Uint8List.fromList(utf8.encode(textContent));
      } else if (base64Content is String) {
        try {
          bytes = base64Decode(base64Content.replaceAll(RegExp(r'\s+'), ''));
        } catch (_) {
          throw FormatException('bad_artifact', relativePath);
        }
      } else {
        throw FormatException('bad_artifact', relativePath);
      }
      final limit = isHtml
          ? AgentWorkspace.htmlBytes
          : AgentWorkspace.documentBytes;
      if (bytes.isEmpty || bytes.length > limit) {
        throw FormatException('bad_artifact', relativePath);
      }
      final modified = at(rawArtifact);
      // Like a turn, a work dated later today is not there yet.
      if (modified.isAfter(local)) {
        skipped++;
        continue;
      }
      final sourceChat = rawArtifact['source_chat'];
      if (sourceChat != null) {
        if (sourceChat is! String || sourceChat == ConversationStore.mainId) {
          throw FormatException('bad_artifact_source', relativePath);
        }
        final chat = conversations
            .where((c) => c['id'] == sourceChat)
            .firstOrNull;
        if (chat == null) {
          throw FormatException('bad_artifact_source', sourceChat);
        }
        final callId = 'demo_artifact_$index';
        final virtualPath = '/workspace/$relativePath';
        final msgs = chat['messages'] as List;
        // Placed among the turns by time, not after all of them.
        final writtenAt = iso(modified);
        final position = msgs.indexWhere(
          (m) => ((m as Map)['time'] as String).compareTo(writtenAt) > 0,
        );
        msgs.insertAll(
          position < 0 ? msgs.length : position,
          <Map<String, dynamic>>[
            {
              'role': 'assistant',
              'content': '',
              'tool_calls': [
                {
                  'id': callId,
                  'type': 'function',
                  'function': {
                    'name': 'file_write',
                    'arguments': jsonEncode({'path': virtualPath}),
                  },
                },
              ],
              'time': writtenAt,
            },
            {
              'role': 'tool',
              'tool_call_id': callId,
              'tool_name': 'file_write',
              'content': jsonEncode({
                'status': 'completed',
                'data': {'path': virtualPath, 'bytes': bytes.length},
              }),
              'time': iso(modified.add(const Duration(seconds: 2))),
            },
          ],
        );
      }
      artifacts.add(
        DemoArtifact(
          relativePath: relativePath,
          bytes: bytes,
          modified: modified,
          sourceChat: sourceChat as String?,
        ),
      );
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
          observedCount > _observedLimit) {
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
      var updated = created;
      var result = Map<String, dynamic>.of(reduced.result)
        ..['created_at'] = created
        ..['updated_at'] = created;
      state = reduced.state;
      final status = row['status'];
      if (status != null) {
        if (status is! String) {
          throw FormatException('bad_life_status', jsonEncode(row));
        }
        final statusOp = '$operation.status';
        final statusInput = <String, dynamic>{
          'op': 'update',
          'kind': row['kind'],
          'id': result['id'],
          'expected_version': 1,
          'status': status,
        };
        try {
          final nextReduced = reduceLife(state, statusInput, statusOp);
          state = nextReduced.state;
          if (row['completed_days_ago'] != null) {
            updated = iso(
              at({
                'days_ago': row['completed_days_ago'],
                'clock': row['completed_clock'] ?? row['clock'] ?? '09:00',
              }),
            );
          }
          result = Map<String, dynamic>.of(nextReduced.result)
            ..['created_at'] = created
            ..['updated_at'] = updated;
          receipts[statusOp] = {
            'hash': lifeFingerprint(statusInput),
            'result': result,
          };
        } on StateError catch (e) {
          throw FormatException('bad_life_status', e.message);
        }
      }
      for (final item in state[lifeCollection(row['kind'] as String)] as List) {
        if (item['id'] == result['id']) {
          item['created_at'] = created;
          item['updated_at'] = updated;
        }
      }
      receipts[operation] = {'hash': lifeFingerprint(input), 'result': result};
    }

    // Optional scheduled rules (compiled with device timezone on writeInto).
    final schedules = <DemoSchedule>[];
    if (seed['schedules'] != null && seed['schedules'] is! List) {
      throw const FormatException('bad_schedule');
    }
    final rawSchedules = seed['schedules'] as List? ?? const [];
    if (rawSchedules.length > 64) {
      throw const FormatException('too_many_schedules');
    }
    final seenSchedules = <String>{};
    for (final raw in rawSchedules) {
      if (raw is! Map) throw const FormatException('bad_schedule');
      final id = raw['id'],
          title = raw['title'],
          goal = raw['goal'],
          acceptance = raw['acceptance'];
      if (id is! String ||
          id.trim().isEmpty ||
          title is! String ||
          title.trim().isEmpty ||
          goal is! String ||
          goal.trim().isEmpty ||
          acceptance is! String ||
          acceptance.trim().isEmpty) {
        throw FormatException('bad_schedule', jsonEncode(raw));
      }
      if (!seenSchedules.add(id)) {
        throw FormatException('duplicate_schedule', id);
      }
      final permission = raw['permission'] ?? 'read_only';
      if (permission is! String ||
          !ScheduleRepository.permissions.contains(permission)) {
        throw FormatException('bad_schedule', id);
      }
      final context = raw['context'];
      if (context is! Map ||
          context.keys.toSet().difference({
            'life',
            'web',
            'workspace',
          }).isNotEmpty ||
          context['life'] is! bool ||
          context['web'] is! bool ||
          (context.containsKey('workspace') && context['workspace'] is! bool)) {
        throw FormatException('bad_schedule', id);
      }
      final rawRule = raw['rule'];
      if (rawRule is! Map ||
          !['once', 'daily', 'weekly'].contains(rawRule['kind']) ||
          rawRule['time'] is! String ||
          !RegExp(r'^(?:[01]\d|2[0-3]):[0-5]\d$').hasMatch(rawRule['time'])) {
        throw FormatException('bad_schedule', id);
      }
      final rule = <String, dynamic>{
        'kind': rawRule['kind'],
        'time': rawRule['time'],
      };
      if (rawRule['kind'] == 'weekly') {
        final days = rawRule['weekdays'];
        if (days is! List ||
            days.isEmpty ||
            days.toSet().length != days.length ||
            !days.every((d) => d is int && d >= 1 && d <= 7)) {
          throw FormatException('bad_schedule', id);
        }
        rule['weekdays'] = List<int>.from(days);
      } else if (rawRule['kind'] == 'once') {
        if (rawRule['days_ago'] is int) {
          rule['date'] = date(rawRule['days_ago'] as int);
        } else if (rawRule['date'] is String &&
            RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(rawRule['date'])) {
          rule['date'] = rawRule['date'];
        } else {
          throw FormatException('bad_schedule', id);
        }
      }
      ({DateTime at, String summary})? lastRun;
      if (raw['last_run'] != null) {
        final lr = raw['last_run'];
        if (lr is! Map ||
            lr['summary'] is! String ||
            (lr['summary'] as String).trim().isEmpty) {
          throw FormatException('bad_schedule', id);
        }
        final runAt = at(lr);
        if (runAt.isAfter(local)) {
          throw FormatException('bad_schedule', id);
        }
        lastRun = (at: runAt, summary: (lr['summary'] as String).trim());
      }
      schedules.add(
        DemoSchedule(
          id: id,
          title: title.trim(),
          goal: goal.trim(),
          acceptance: acceptance.trim(),
          permission: permission,
          context: Map<String, dynamic>.from(context),
          rule: rule,
          lastRun: lastRun,
        ),
      );
    }

    // Optional prebuilt diary entries bound to real seeded user messages.
    String? diaryJson;
    var diaryCount = 0;
    if (seed['diary'] != null && seed['diary'] is! List) {
      throw const FormatException('bad_diary');
    }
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
        final rawMood = row['mood'];
        if (rawMood != null && DiaryMood.parse(rawMood) == null) {
          throw FormatException('bad_diary_mood', day);
        }
        diaryEntries.add({
          'id': 'demo-$pack-$day',
          'day': day,
          'text': (row['text'] as String).trim(),
          if (rawMood is String) 'mood': rawMood,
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

          final citedRecords = [
            for (final id in evidenceIds) originalsById[id]!,
          ];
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

          final Map<String, dynamic> brief;
          try {
            brief = normalizeTimelineBrief(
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
                if (card.containsKey('actions')) 'actions': card['actions'],
                if (card.containsKey('question')) 'question': card['question'],
                if (card.containsKey('people')) 'people': card['people'],
                if (card.containsKey('closing')) 'closing': card['closing'],
              },
              evidenceIds,
              originalsById,
              strict: true,
            );
          } on ProfileValidationFailure catch (e) {
            throw FormatException('invalid_profile', '$e');
          }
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

    String? userName;
    if (seed.containsKey('user_name')) {
      final value = seed['user_name'];
      if (value is! String || !userNameValid(value)) {
        throw const FormatException('bad_user_name');
      }
      userName = value.trim();
    }

    // Optional system calendar events written directly on import.
    final calendarEvents = <DemoCalendarEvent>[];
    if (seed['calendar_events'] != null && seed['calendar_events'] is! List) {
      throw const FormatException('bad_calendar_event');
    }
    for (final (index, rawEvent)
        in (seed['calendar_events'] as List? ?? const []).indexed) {
      if (rawEvent is! Map) {
        throw FormatException('bad_calendar_event', '$index');
      }
      final title = rawEvent['title'];
      if (title is! String ||
          title.trim().isEmpty ||
          title.trim().length > 200) {
        throw FormatException('bad_calendar_event', '$index');
      }
      final offsetKey = rawEvent.containsKey('day_offset')
          ? 'day_offset'
          : 'days_ago';
      if (rawEvent[offsetKey] is! int) {
        throw FormatException('bad_calendar_event', '$index');
      }
      final start = at(rawEvent, key: offsetKey);
      final duration = rawEvent['duration_minutes'] ?? 60;
      if (duration is! int || duration < 5 || duration > 1440) {
        throw FormatException('bad_calendar_event', '$index');
      }
      final location = rawEvent['location'];
      if (location != null &&
          (location is! String || location.trim().length > 200)) {
        throw FormatException('bad_calendar_event', '$index');
      }
      final note = rawEvent['note'];
      if (note != null && (note is! String || note.trim().length > 4000)) {
        throw FormatException('bad_calendar_event', '$index');
      }
      final alarm = rawEvent['alarm_minutes'];
      if (alarm != null && (alarm is! int || alarm < 0 || alarm > 10080)) {
        throw FormatException('bad_calendar_event', '$index');
      }
      calendarEvents.add(
        DemoCalendarEvent(
          title: title.trim(),
          start: start,
          end: start.add(Duration(minutes: duration)),
          location: (location as String?)?.trim(),
          note: (note as String?)?.trim(),
          alarmMinutes: alarm as int?,
        ),
      );
    }

    final today = _weekdays[local.weekday - 1];
    final assumed = seed['assumes_today'];
    return DemoSeed(
      userName: userName,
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
      artifacts: artifacts,
      schedules: schedules,
      calendarEvents: calendarEvents,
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

  /// Compiles [schedules] against [clock] at [now] so every rule has a future
  /// `next_slot`, plus completed historical runs and persisted task outputs.
  Future<({String snapshot, Map<String, String> runTasks})>
  buildSchedulesPayload({
    required String deviceId,
    required ScheduleClock clock,
    required DateTime now,
  }) async {
    final zone = await clock.localTimezone();
    final persistence = _MemoryPersistence();
    final repo = ScheduleRepository(
      persistence,
      deviceId: deviceId,
      clock: clock,
      now: () => now,
    );
    await repo.open();
    final createdIds = <DemoSchedule, String>{};
    try {
      for (final s in schedules) {
        final rule = Map<String, dynamic>.from(s.rule)..['timezone'] = zone;
        final created = await repo.create({
          'title': s.title,
          'goal': s.goal,
          'acceptance': s.acceptance,
          'permission': s.permission,
          'provider': 'demo-seed',
          'context': s.context,
          'rule': rule,
        });
        createdIds[s] = created['id'] as String;
      }
    } finally {
      repo.dispose();
    }
    final data =
        jsonDecode(await persistence.read() ?? '{}') as Map<String, dynamic>;
    final items = (data['items'] as List).cast<Map<String, dynamic>>();
    final runs = <Map<String, dynamic>>[];
    final runTasks = <String, String>{};
    for (final s in schedules) {
      final generatedId = createdIds[s]!;
      final item = items.firstWhere((row) => row['id'] == generatedId);
      item['id'] = s.id;
      // Shown, never run: no model is bound to 'demo-seed', so a wake would
      // only create a task that fails.
      item['enabled'] = false;
      if (s.lastRun case final lr?) {
        final runAt = lr.at.toLocal();
        final day = diaryDay(runAt);
        final time =
            '${runAt.hour.toString().padLeft(2, '0')}:${runAt.minute.toString().padLeft(2, '0')}';
        final scheduledIso = runAt.toUtc().toIso8601String();
        final finishedIso = runAt
            .add(const Duration(seconds: 24))
            .toUtc()
            .toIso8601String();
        final runId = lifeFingerprint({
          'owner': deviceId,
          'schedule': s.id,
          'slot': '$zone:$day:$time',
        });
        final taskId = 'task-$runId';
        runs.add({
          'run_id': runId,
          'schedule_id': s.id,
          'definition': Map<String, dynamic>.from(item),
          'slot': {
            'scheduled_at': scheduledIso,
            'local_date': day,
            'local_time': time,
            'slot_key': '$zone:$day:$time',
          },
          'status': 'completed',
          'control_revision': 1,
          'task_id': taskId,
          'claimed_at': scheduledIso,
          'finished_at': finishedIso,
        });
        runTasks['nova.schedule.task.$runId'] = jsonEncode({
          'schema_version': 1,
          'conversations': [
            {
              'id': taskId,
              'backend': 'local',
              'messages': [
                {
                  'role': 'assistant',
                  'content': lr.summary,
                  'time': finishedIso,
                },
              ],
            },
          ],
        });
      }
    }
    data['runs'] = runs;
    return (snapshot: jsonEncode(data), runTasks: runTasks);
  }

  /// Writes the files (and optional keychain/workspace state) into [space],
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
    if (userName case final name?) {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(
        spaceIdentityKey(userNamePreferenceKey, space),
        name,
      );
    }

    if (artifacts.isNotEmpty) {
      final workspaceRoot = Directory('${directory.path}/nova-workspace');
      await workspaceRoot.create(recursive: true);
      for (final artifact in artifacts) {
        final file = File('${workspaceRoot.path}/${artifact.relativePath}');
        await file.parent.create(recursive: true);
        await file.writeAsBytes(artifact.bytes, flush: true);
        try {
          await file.setLastModified(artifact.modified);
        } catch (_) {}
      }
    }

    if (profileEntries != null ||
        schedules.isNotEmpty ||
        (hasObservedMemories && latestMessageEpochMs != null)) {
      await SpaceStorage.runScoped(space, () async {
        if (profileEntries != null || schedules.isNotEmpty) {
          final publication = LocalPublicationContext(
            SecureContextPersistence('nova.local.publication.v1'),
            spaceId: space.id,
          );
          try {
            await publication.open();
            if (profileEntries != null) {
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
            }
            if (schedules.isNotEmpty) {
              final payload = await buildSchedulesPayload(
                deviceId: publication.deviceId,
                clock: ScheduleClock(),
                now: DateTime.now(),
              );
              await SecureContextPersistence(
                'nova.local.schedules.v1',
              ).write(payload.snapshot);
              for (final entry in payload.runTasks.entries) {
                await SecureContextPersistence(entry.key).write(entry.value);
              }
            }
          } finally {
            publication.dispose();
          }
        }
        if (hasObservedMemories && latestMessageEpochMs != null) {
          await SecureContextPersistence('nova.memory.observer.v1').write(
            jsonEncode({'schema_version': 1, 'through': latestMessageEpochMs}),
          );
        }
      });
    }
  }

  /// Removes keychain keys written by [writeInto] when a seeded import fails.
  static Future<void> cleanup(SpaceRecord space) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.remove(spaceIdentityKey(userNamePreferenceKey, space));
    } catch (_) {}
    await SpaceStorage.runScoped(space, () async {
      try {
        final raw = await SecureContextPersistence(
          'nova.local.schedules.v1',
        ).read();
        if (raw != null) {
          final runs = (jsonDecode(raw) as Map?)?['runs'];
          if (runs is List) {
            for (final run in runs) {
              if (run is Map && run['run_id'] is String) {
                await SecureContextPersistence(
                  'nova.schedule.task.${run['run_id']}',
                ).delete();
              }
            }
          }
        }
      } catch (_) {}
      for (final key in const [
        'nova.local.publication.v1',
        'nova.profile.local.v1',
        'nova.memory.observer.v1',
        'nova.local.schedules.v1',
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

const _calendarPermissionErrors = {
  'calendar_permission_required',
  'permission_denied',
  'permission_required_in_settings',
};

String _calendarEventKey(String title, DateTime start) =>
    '${title.trim()}|${start.toUtc().millisecondsSinceEpoch ~/ 60000}';

/// Writes [events] straight into the device's system Calendar via the native
/// bridge (`requestPermission`, `query`, `save`). Duplicate title + start-minute
/// events are skipped when Calendar read access is available; errors are
/// returned rather than thrown so Space seeding is never aborted.
Future<({int created, int skipped, String? error})> syncDemoCalendarEvents(
  List<DemoCalendarEvent> events, {
  LocalAgent? agent,
  TargetPlatform? platform,
}) async {
  if (events.isEmpty ||
      !nativeCalendarSupported(platform ?? defaultTargetPlatform)) {
    return (created: 0, skipped: 0, error: null);
  }
  final localAgent = agent ?? const NativeLocalAgent();
  try {
    await localAgent.call('requestPermission', {'permission': 'calendar'});
  } on PlatformException catch (e) {
    return (created: 0, skipped: 0, error: e.code);
  } catch (_) {
    return (created: 0, skipped: 0, error: 'calendar_unavailable');
  }

  final existing = <String>{};
  var minStart = events.first.start;
  var maxEnd = events.first.end;
  for (final event in events.skip(1)) {
    if (event.start.isBefore(minStart)) minStart = event.start;
    if (event.end.isAfter(maxEnd)) maxEnd = event.end;
  }
  try {
    final queried = await localAgent.call('query', {
      'scope': 'calendar',
      'start': minStart
          .subtract(const Duration(days: 1))
          .toUtc()
          .toIso8601String(),
      'end': maxEnd.add(const Duration(days: 1)).toUtc().toIso8601String(),
      'request_permission': false,
    });
    if (queried is Map &&
        queried['available'] == true &&
        queried['items'] is List) {
      for (final item in queried['items'] as List) {
        if (item is! Map) continue;
        final title = item['title'];
        final rawStart = item['start'];
        if (title is String && rawStart is String) {
          final parsed = DateTime.tryParse(rawStart);
          if (parsed != null) {
            existing.add(_calendarEventKey(title, parsed));
          }
        }
      }
    }
  } catch (_) {
    // Write-only access or query failure: still try creating events below.
  }

  var created = 0, skipped = 0;
  String? firstError;
  for (final event in events) {
    final key = _calendarEventKey(event.title, event.start);
    if (existing.contains(key)) {
      skipped++;
      continue;
    }
    try {
      final result = await saveNativeCalendar(localAgent, {
        'scope': 'calendar',
        'action': {
          'tool': 'calendar',
          'input': {
            'op': 'create',
            'title': event.title,
            'start': event.start.toUtc().toIso8601String(),
            'end': event.end.toUtc().toIso8601String(),
            if (event.location != null && event.location!.isNotEmpty)
              'location': event.location,
            if (event.note != null && event.note!.isNotEmpty)
              'note': event.note,
            if (event.alarmMinutes != null) 'alarm_minutes': event.alarmMinutes,
          },
        },
      });
      if (result['status'] == 'completed') {
        created++;
        existing.add(key);
      } else {
        final reason = result['reason']?.toString() ?? 'save_failed';
        if (_calendarPermissionErrors.contains(reason)) {
          return (created: created, skipped: skipped, error: reason);
        }
        firstError ??= reason;
      }
    } catch (e) {
      firstError ??= e.toString();
    }
  }
  return (created: created, skipped: skipped, error: firstError);
}
