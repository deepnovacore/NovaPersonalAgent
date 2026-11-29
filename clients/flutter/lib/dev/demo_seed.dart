import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';

import '../conversation/local_conversation_store.dart';
import '../memory/local_memory_store.dart';
import '../personal/life_reducer.dart';
import '../personal/local_life.dart';
import '../space/space_storage.dart';

/// Development builds only: turns a demo `seed.json` (relative days, see
/// the private demo packs) into the three files of a fresh standalone Space.
/// Profile, timeline and diary are not seeded; the real engines derive them.
final class DemoSeed {
  const DemoSeed({
    required this.name,
    required this.conversations,
    required this.memory,
    required this.life,
    required this.turns,
    required this.skipped,
    this.weekdayMismatch,
  });

  final String name;

  /// File contents, keyed by nothing else: each is written as is.
  final String conversations, memory, life;

  /// Messages written, and turns left out because they would lie in the future.
  final int turns, skipped;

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
    final userTexts = <String>[];
    final conversations = <Map<String, dynamic>>[];
    for (final chat in (seed['conversations'] as List? ?? const [])) {
      final id = (chat as Map)['id'] as String? ?? ConversationStore.mainId;
      if (conversations.any((c) => c['id'] == id)) {
        throw FormatException('duplicate_conversation', id);
      }
      final seen = <DateTime>{};
      final messages = <Map<String, dynamic>>[];
      final rows = (chat['turns'] as List).cast<Map>().toList()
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
        userTexts.add(user);
        messages
          ..add({'role': 'user', 'content': user, 'time': iso(sent)})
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

    // Explicit memories only; observed ones are left for the device to notice.
    final entries = <Map<String, dynamic>>[];
    final memoryRows = (seed['memories'] as List? ?? const []).cast<Map>();
    if (memoryRows.length > LocalMemoryStore.explicitLimit) {
      throw const FormatException('too_many_memories');
    }
    for (final row in memoryRows) {
      if (entries.any((e) => e['id'] == row['id'])) {
        throw FormatException('duplicate_memory', '${row['id']}');
      }
      final quote = row['quote'];
      if (quote is! String || !userTexts.any((u) => u.contains(quote))) {
        throw FormatException('quote_not_said', '${row['id']}');
      }
      final entry = LocalMemoryEntry(
        id: row['id'] as String,
        kind: row['kind'] as String,
        text: row['text'] as String,
        quote: quote,
        createdAt: at(row),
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
      turns: turns,
      skipped: skipped,
      weekdayMismatch: assumed is String && assumed != today ? assumed : null,
    );
  }

  /// Writes the files into [space]'s directory, before anything opens it.
  Future<void> writeInto(SpaceRecord space) async {
    final directory = await SpaceStorage.directory(space: space);
    for (final (file, value) in [
      ('local-conversations-v1.json', conversations),
      ('local_memory.json', memory),
      ('local-life-v2.json', life),
    ]) {
      await FileLifePersistence(File('${directory.path}/$file')).write(value);
    }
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
