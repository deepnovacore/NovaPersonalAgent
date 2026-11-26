import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/local_publication.dart';
import 'package:nova_mobile/context/profile_entries.dart';
import 'package:nova_mobile/context/profile_repository.dart';
import 'package:nova_mobile/context/profile_writer.dart';
import 'package:nova_mobile/context/source_store.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

/// "忘掉这段": a forgotten profile item is hidden on read, survives later
/// publications and reopening, and is never appended again.
void main() {
  test('forgotten items stay forgotten across publications', () async {
    final now = DateTime.utc(2026, 11, 20);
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
          'body': {'content': '{"text":"本人喜欢夜跑，也在写示例项目"}'},
        },
      ],
      nextPage: null,
      windowEnd: now,
    );
    await source.grantProcessing('provider', 'profile', true);
    final publication = LocalPublicationContext(MemoryLifePersistence());
    await publication.open();
    final storage = MemoryLifePersistence();
    final repo = ProfileRepository(storage, publication, source);
    final id = source.messages('chat').single['evidence_id'] as String;
    Map<String, dynamic> interest(String label) => {
      'id': profileItemBaseId('interests', label),
      'label': label,
      'detail': '',
      'refs': [id],
      'added_at': now.toIso8601String(),
    };
    Future<void> publish(List<Map<String, dynamic>> interests) => repo.publish(
      jsonEncode([
        {
          'key': 'about',
          'kind': 'profile',
          'text': '本人在写示例项目。',
          'evidence_ids': [id],
        },
        {
          'key': 'interests',
          'kind': 'profile',
          'text': profileSectionText('interests', interests),
          'evidence_ids': [id],
          'items': interests,
        },
      ]),
      sourceRevision: source.revision,
      consentRevision: source.processingRevision,
      provider: 'provider',
    );
    List<String> labels(ProfileRepository repository) => [
      for (final entry in repository.value!['entries'] as List)
        if (entry['key'] == 'interests')
          for (final item in entry['items'] as List) item['label'] as String,
    ];

    await publish([interest('夜跑'), interest('示例项目')]);
    expect(labels(repo), ['夜跑', '示例项目']);

    // Full-width and case differences are the same name.
    await repo.suppress('interests', ['  夜跑 ']);
    await repo.suppress('about', ['本人在写示例项目。']);
    expect(labels(repo), ['示例项目']);
    expect(
      (repo.value!['entries'] as List).where((e) => e['key'] == 'about'),
      isEmpty,
    );
    final interests = (repo.value!['entries'] as List).singleWhere(
      (e) => e['key'] == 'interests',
    );
    expect(interests['text'], '示例项目');
    expect(repo.suppressedNames, {'interests|夜跑', 'about|本人在写示例项目。'});

    // A later publication that still names it does not bring it back.
    await publish([interest('夜跑'), interest('示例项目')]);
    expect(labels(repo), ['示例项目']);

    // Reopening from storage keeps the list.
    final reopened = ProfileRepository(storage, publication, source);
    await reopened.open();
    expect(labels(reopened), ['示例项目']);
    expect(reopened.suppressedNames, contains('interests|夜跑'));

    // Brought back from the forgotten list, it shows again.
    expect(reopened.suppressedRows.first, (
      section: 'about',
      name: '本人在写示例项目。',
    ));
    await reopened.unsuppress('interests', '夜跑');
    expect(labels(reopened), ['夜跑', '示例项目']);
    expect(reopened.suppressedNames, {'about|本人在写示例项目。'});

    // Nothing stored, nothing to forget.
    final empty = ProfileRepository(
      MemoryLifePersistence(),
      publication,
      source,
    );
    await empty.suppress('interests', ['夜跑']);
    expect(empty.value, isNull);
    publication.dispose();
  });

  test('the writer never appends a forgotten name again', () async {
    final now = DateTime.utc(2026, 11, 20, 4);
    final writer = ProfileWriter(
      now: () => now,
      complete: (stage, instructions, input) async => stage == 'observations'
          ? {
              'interests': [
                {
                  'label': '夜跑',
                  'refs': ['e1'],
                },
                {
                  'label': '读书',
                  'refs': ['e1'],
                },
              ],
            }
          : {},
    );
    final entries =
        (jsonDecode(
                  await writer.generate(
                    [
                      {
                        'evidence_id': 'e1',
                        'chat': 'c1',
                        'relation': 'self',
                        'created_at': DateTime.utc(
                          2026,
                          11,
                          19,
                          8,
                        ).toIso8601String(),
                        'text': '本人最近在读书，也想重新开始夜跑',
                      },
                    ],
                    priorProfileState: {
                      'seen_ids': <String>[],
                      'compacted_on': '2026-11-20',
                      'appended_since_compaction': 0,
                    },
                    suppressedNames: {'interests|夜跑'},
                  ),
                )
                as List)
            .cast<Map>();
    final interests = entries.singleWhere((e) => e['key'] == 'interests');
    expect(
      [for (final item in interests['items'] as List) item['label']],
      ['读书'],
    );
  });
}
