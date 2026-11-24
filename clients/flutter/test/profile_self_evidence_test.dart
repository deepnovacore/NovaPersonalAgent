import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/profile_repository.dart';
import 'package:nova_mobile/context/profile_writer.dart';

void main() {
  final records = <Map<String, dynamic>>[
    {
      'evidence_id': 'e1',
      'chat': 'c',
      'relation': 'self',
      'created_at': '2026-10-19T00:00:00Z',
      'text': '本人提出核对项目计划',
    },
    {
      'evidence_id': 'e2',
      'chat': 'c',
      'relation': 'participant',
      'created_at': '2026-10-19T00:01:00Z',
      'text': '同事声称已经完成实现',
    },
  ];
  final timeline = [
    {
      'text': '同事汇报实现完成',
      'evidence_ids': ['e2'],
      'time_ref': 'e2',
    },
  ];
  // A profile section needs at least one message the user sent; messages
  // from others may add context next to it.
  for (final refs in [
    ['e1', 'e2'],
    ['e1'],
  ]) {
    test('profile self evidence accepts $refs', () {
      final entries =
          jsonDecode(
                ProfileWriter.encodeEntries({
                  'timeline': timeline,
                  'profile': {
                    'about': {'text': '本人提出核对项目计划', 'evidence_ids': refs},
                  },
                }, records),
              )
              as List;
      expect(entries.where((e) => e['kind'] == 'profile'), hasLength(1));
    });
  }
  test('a profile section citing only others is rejected', () {
    expect(
      () => ProfileWriter.encodeEntries({
        'timeline': timeline,
        'profile': {
          'about': {
            'text': '错误归因本人',
            'evidence_ids': ['e2'],
          },
        },
      }, records),
      throwsA(
        isA<ProfileValidationFailure>()
            .having((e) => e.message, 'code', 'profile_requires_self_evidence')
            .having(
              (e) => e.detail['path'],
              'path',
              'profile.about.evidence_ids',
            ),
      ),
    );
  });
  test('a todo citing a message by someone else is rejected', () {
    // The user replied; the task itself was someone else's request.
    expect(
      () => ProfileWriter.encodeEntries({
        'timeline': timeline,
        'todos': [
          {
            'text': '同事请本人完成实现',
            'evidence_ids': ['e1', 'e2'],
            'time_ref': 'e1',
          },
        ],
      }, records),
      throwsA(
        isA<ProfileValidationFailure>()
            .having((e) => e.message, 'code', 'profile_requires_self_evidence')
            .having((e) => e.detail['path'], 'path', 'todos[0].evidence_ids')
            .having((e) => e.detail['invalid_references'], 'refs', [
              {'evidence_id': 'e2', 'relation': 'participant'},
            ]),
      ),
    );
    final accepted =
        jsonDecode(
              ProfileWriter.encodeEntries({
                'timeline': timeline,
                'todos': [
                  {
                    'text': '本人提出核对项目计划',
                    'evidence_ids': ['e1'],
                    'time_ref': 'e1',
                  },
                ],
              }, records),
            )
            as List;
    expect(accepted.where((e) => e['kind'] == 'todo_candidate'), hasLength(1));
  });
  test(
    'todo and legacy entry errors identify exact unsupported references without changing rules',
    () {
      for (final legacy in [false, true]) {
        final output = <String, dynamic>{
          if (legacy)
            'entries': [
              {
                'key': 'candidate',
                'kind': 'todo_candidate',
                'text': '未核实承诺',
                'evidence_ids': ['e2'],
                'time_ref': 'e2',
              },
            ]
          else
            'todos': [
              {
                'text': '未核实承诺',
                'evidence_ids': ['e2'],
                'time_ref': 'e2',
              },
            ],
        };
        expect(
          () => ProfileWriter.encodeEntries(output, records),
          throwsA(
            isA<ProfileValidationFailure>().having(
              (e) => e.detail['path'],
              'path',
              legacy ? 'entries[0].evidence_ids' : 'todos[0].evidence_ids',
            ),
          ),
        );
      }
    },
  );
}
