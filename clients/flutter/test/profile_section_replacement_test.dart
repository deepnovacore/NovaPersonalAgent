import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/local_publication.dart';
import 'package:nova_mobile/context/profile_entries.dart';
import 'package:nova_mobile/context/profile_repository.dart';
import 'package:nova_mobile/context/source_store.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

/// A profile stored by the parent version holds single-text `work` and
/// `interests`. Upgrading replaces a section only when structured items for
/// that same section are published.
void main() {
  test(
    'legacy single-text sections survive until their own items are published',
    () async {
      final now = DateTime.utc(2026, 10, 18);
      final source = SourceStore(MemoryLifePersistence(), now: () => now);
      await source.bind('fixture:self', 1);
      await source.select('chat', DateTime.utc(1970));
      await source.ingestPage(
        source.fence('chat'),
        [
          {
            'message_id': 'm',
            'sender': {'id_type': 'open_id', 'id': 'self'},
            'create_time': '${now.millisecondsSinceEpoch}',
            'msg_type': 'text',
            'body': {'content': '{"text":"本人整理示例项目接口"}'},
          },
        ],
        nextPage: null,
        windowEnd: now,
      );
      await source.grantProcessing('provider', 'profile', true);
      final publication = LocalPublicationContext(MemoryLifePersistence());
      await publication.open();
      final repo = ProfileRepository(
        MemoryLifePersistence(),
        publication,
        source,
      );
      final id = source.messages('chat').single['evidence_id'] as String;
      Map<String, dynamic> prose(String key, String text) => {
        'key': key,
        'kind': 'profile',
        'text': text,
        'evidence_ids': [id],
      };
      Future<void> publish(
        List<Map<String, dynamic>> entries, {
        Map<String, dynamic>? state,
      }) => repo.publish(
        jsonEncode(entries),
        sourceRevision: source.revision,
        consentRevision: source.processingRevision,
        provider: 'provider',
        profileState: state,
      );
      Map<String, dynamic> section(String key) =>
          ((repo.value!['entries'] as List).cast<Map>().singleWhere(
            (e) => e['key'] == key,
          )).cast<String, dynamic>();
      Set<Object?> keys() => {
        for (final e in repo.value!['entries'] as List) e['key'],
      };

      // Parent-version publication.
      await publish([
        prose('about', '本人负责示例项目。'),
        prose('work', '示例项目：整理接口'),
        prose('interests', '接口设计'),
      ]);
      const state = {'seen_ids': <String>[], 'appended_since_compaction': 1};
      // A first appended round that produced nothing structured.
      await publish([], state: state);
      expect(keys(), {'about', 'work', 'interests'});
      // A round that produced a single keyword.
      await publish([
        {
          'key': 'keywords',
          'kind': 'profile',
          'text': '接口',
          'evidence_ids': [id],
          'items': [
            {
              'id': profileItemBaseId('keywords', '接口'),
              'text': '接口',
              'refs': [id],
              'added_at': now.toIso8601String(),
            },
          ],
        },
      ], state: state);
      expect(keys(), {'about', 'work', 'interests', 'keywords'});
      expect(section('work')['text'], '示例项目：整理接口');
      // Structured work replaces the legacy work text only.
      await publish([
        {
          'key': 'work',
          'kind': 'profile',
          'text': '示例项目：本人整理接口',
          'evidence_ids': [id],
          'items': [
            {
              'id': profileItemBaseId('work', '示例项目'),
              'title': '示例项目',
              'text': '本人整理接口',
              'refs': [id],
              'added_at': now.toIso8601String(),
            },
          ],
        },
      ], state: state);
      expect(section('work')['items'], hasLength(1));
      expect(section('interests')['text'], '接口设计');
      expect(section('about')['text'], '本人负责示例项目。');
      // A round in which the writer judged the work items invalid removes
      // the section instead of preserving it as "not produced this round".
      await repo.publish(
        jsonEncode([]),
        sourceRevision: source.revision,
        consentRevision: source.processingRevision,
        provider: 'provider',
        profileState: state,
        invalidatedProfileSections: {'work'},
      );
      expect(keys(), {'about', 'interests', 'keywords'});
    },
  );
}
