import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/profile_writer.dart';

/// Style is observed and compacted like the other sections but never
/// published: it reaches the user only as the about's second paragraph.
void main() {
  Map<String, dynamic> record(String id, String relation) => {
    'evidence_id': id,
    'chat': 'c1',
    'relation': relation,
    'created_at': '2026-10-2${id.substring(1)}T08:00:00.000Z',
    'local_date': '2026-10-2${id.substring(1)}',
    'text': relation == 'self' ? '先小范围试一下，结果出来再扩' : '这个方案你看看',
  };

  test('a style item must cite only the user own messages', () {
    final messages = [record('e1', 'self'), record('e2', 'participant')];
    final result = ProfileWriter.batchCandidates({
      'style': [
        {
          'text': '先小范围试，再扩大',
          'refs': ['e1'],
        },
        {
          'text': '凡事先看别人方案',
          'refs': ['e1', 'e2'],
        },
      ],
    }, messages);
    expect(result.error, isNull);
    expect([for (final item in result.items) item['text']], ['先小范围试，再扩大']);
  });

  test(
    'style stays in the state, never in the published entries, and returns next round',
    () async {
      final records = [record('e1', 'self'), record('e2', 'self')];
      Map<String, dynamic>? compactInput;
      var about = '';
      ProfileWriter writer() => ProfileWriter(
        now: () => DateTime.utc(2026, 10, 30),
        onProfilePublish: (_, _) async {},
        complete: (stage, instructions, input) async {
          if (stage == 'profile_compact') {
            compactInput = input;
            expect(instructions, contains('about分三段'));
            return {
              'about': '在做端侧助手。\n做事先小范围试，再扩大。\n最近在发新版本。',
              'work': [
                for (final item in input['work'] as List)
                  {
                    'title': item['title'],
                    'text': item['text'],
                    'from': [item['id']],
                  },
              ],
              'interests': [],
              'keywords': [],
              'style': [
                for (final item in input['style'] as List)
                  {
                    'text': item['text'],
                    'from': [item['id']],
                  },
              ],
            };
          }
          return {
            'work': [
              {
                'title': '端侧助手',
                'text': '在发新版本',
                'refs': ['e1'],
              },
            ],
            'interests': [],
            'keywords': [],
            'style': [
              {
                'text': '先小范围试，再扩大',
                'refs': ['e1', 'e2'],
              },
            ],
          };
        },
      );
      final first = writer();
      final entries = (jsonDecode(await first.generate(records)) as List)
          .cast<Map<String, dynamic>>();
      expect(entries.map((e) => e['key']), isNot(contains('style')));
      about = entries.firstWhere((e) => e['key'] == 'about')['text'];
      expect(about.split('\n'), hasLength(3));
      final state = first.profileState!;
      expect([for (final item in state['style'] as List) item['text']], [
        '先小范围试，再扩大',
      ]);
      expect(compactInput!['style'], hasLength(1));

      // The next round reads style back from the state and compacts it again.
      compactInput = null;
      final second = writer();
      await second.generate(
        records,
        priorProfile: entries,
        priorProfileState: state,
        forceCompaction: true,
      );
      expect([
        for (final item in compactInput!['style'] as List) item['text'],
      ], ['先小范围试，再扩大']);
    },
  );

  test(
    'a rewritten about cites the style sources, so revoking one withdraws it',
    () async {
      final records = [record('e1', 'self'), record('e2', 'self')];
      Map<String, dynamic>? compactInput;
      ProfileWriter writer() => ProfileWriter(
        now: () => DateTime.utc(2026, 10, 30),
        onProfilePublish: (_, _) async {},
        complete: (stage, instructions, input) async {
          if (stage == 'profile_compact') {
            compactInput = input;
            return {
              'about': '在做端侧助手。\n做事先小范围试，再扩大。\n最近在发新版本。',
              for (final section in ['work', 'interests', 'keywords', 'style'])
                section: [
                  for (final item in input[section] as List)
                    {
                      ...{
                        for (final field in (item as Map).entries)
                          if (field.key != 'id' && field.key != 'added_at')
                            field.key: field.value,
                      },
                      'from': [item['id']],
                    },
                ],
            };
          }
          // Work cites e1 only; style cites e2 only.
          return {
            'work': [
              {
                'title': '端侧助手',
                'text': '在发新版本',
                'refs': ['e1'],
              },
            ],
            'interests': [],
            'keywords': [],
            'style': [
              {
                'text': '先小范围试，再扩大',
                'refs': ['e2'],
              },
            ],
          };
        },
      );
      final first = writer();
      final entries = (jsonDecode(await first.generate(records)) as List)
          .cast<Map<String, dynamic>>();
      final about = entries.firstWhere((e) => e['key'] == 'about');
      expect(about['evidence_ids'], containsAll(['e1', 'e2']));

      // e2 is no longer readable: the about written from it is not carried.
      compactInput = null;
      await writer().generate(
        [records.first],
        priorProfile: entries,
        priorProfileState: first.profileState,
      );
      expect(compactInput, isNotNull);
      expect(compactInput!['about'], '');
      expect(compactInput!['style'], isEmpty);
    },
  );
}
