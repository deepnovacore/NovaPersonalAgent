import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/profile_repository.dart'
    show profileRepairReason;
import 'package:nova_mobile/context/profile_validation.dart';
import 'package:nova_mobile/context/timeline_brief.dart';

void main() {
  final originals = <String, dynamic>{
    'e1': {'evidence_id': 'e1', 'text': 'Alex 说方案周五前提交，Sam 负责评审'},
    'e2': {'evidence_id': 'e2', 'text': '评审排在下周一'},
  };
  Map<String, dynamic> brief({
    List<Map<String, dynamic>>? facts,
    Map<String, dynamic> extra = const {},
  }) => {
    'title': '方案提交',
    'status_label': '',
    'facts':
        facts ??
        [
          {'text': '方案周五前提交', 'ref': 'e1', 'quote': '方案周五前提交'},
        ],
    'why_now': '影响评审排期',
    'next_steps': [],
    'uncertainty': '',
    ...extra,
  };
  Map<String, dynamic> normalize(Map<String, dynamic> value) =>
      normalizeTimelineBrief(value, ['e1', 'e2'], originals);

  test('a quote that is not verbatim is dropped and the fact kept', () {
    final result = normalize(
      brief(
        facts: [
          {'text': '方案周五前提交', 'ref': 'e1', 'quote': '方案在周五前提交完'},
          {'text': '评审安排', 'ref': 'e2', 'quote': '   '},
        ],
      ),
    );
    final facts = result['facts'] as List;
    expect(facts, hasLength(2));
    expect(facts[0].containsKey('quote'), isFalse);
    expect(facts[0]['ref'], 'e1');
    expect(facts[1].containsKey('quote'), isFalse);
  });

  group('kind and category', () {
    Map<String, dynamic> strict(Map<String, dynamic> value) =>
        normalizeTimelineBrief(value, ['e1', 'e2'], originals, strict: true);
    // A rejection the pipeline sends back for its bounded format repair.
    Matcher rejects(String reason) => throwsA(
      isA<ProfileValidationFailure>()
          .having((e) => e.detail['reason'], 'reason', reason)
          .having(profileRepairReason, 'repair', isNotNull),
    );
    test('a stored legacy card without them still reads', () {
      final value = normalize(brief());
      expect(value['kind'], 'insight');
      expect(value['category'], '');
    });
    test('a newly written card must state both', () {
      expect(
        () => strict(brief(extra: {'category': '交付'})),
        rejects('brief_kind'),
      );
      expect(
        () => strict(brief(extra: {'kind': 'deadline'})),
        rejects('brief_category'),
      );
      expect(
        () => strict(brief(extra: {'kind': 'deadline', 'category': '  '})),
        rejects('brief_category'),
      );
      final value = strict(
        brief(extra: {'kind': 'deadline', 'category': '交付'}),
      );
      expect(value['kind'], 'deadline');
      expect(value['category'], '交付');
    });
  });

  test('a verbatim quote is kept', () {
    final facts = normalize(brief())['facts'] as List;
    expect(facts.single['quote'], '方案周五前提交');
  });

  test('a fact citing missing evidence is dropped, the card kept', () {
    final facts =
        normalize(
              brief(
                facts: [
                  {'text': '方案周五前提交', 'ref': 'e1'},
                  {'text': '编造的事实', 'ref': 'e9', 'quote': '不存在'},
                  {'text': '未列入引用', 'ref': 'e3'},
                ],
              ),
            )['facts']
            as List;
    expect(facts, hasLength(1));
    expect(facts.single['ref'], 'e1');
  });

  test('a card whose every fact cites missing evidence is rejected', () {
    expect(
      () => normalize(
        brief(
          facts: [
            {'text': '编造的事实', 'ref': 'e9'},
          ],
        ),
      ),
      throwsA(isA<ProfileValidationFailure>()),
    );
  });

  test('people keep only names found in the cited originals', () {
    final result = normalize(
      brief(
        extra: {
          'people': [
            {'name': 'Alex'},
            {'name': 'Jordan'},
            {'name': 'Sam', 'ref': 'e1'},
          ],
        },
      ),
    );
    expect(result['people'], [
      {'name': 'Alex'},
      {'name': 'Sam'},
    ]);
  });

  test('display text over the contract limit is shortened, not rejected', () {
    final result = normalize(
      brief(
        extra: {
          'why_now': '长' * 200,
          'uncertainty': '缺' * 170,
          'next_steps': [
            {'title': '提交', 'detail': '细' * 120},
          ],
        },
      ),
    );
    expect((result['why_now'] as String).length, 160);
    expect((result['uncertainty'] as String).length, 160);
    expect(
      ((result['next_steps'] as List).single['detail'] as String).length,
      100,
    );
  });

  test(
    'kind and category default for legacy cards and are kept when given',
    () {
      final legacy = normalize(brief());
      expect(legacy['kind'], 'insight');
      expect(legacy['category'], '');
      final current = normalize(
        brief(extra: {'kind': 'deadline', 'category': '交付'}),
      );
      expect(current['kind'], 'deadline');
      expect(current['category'], '交付');
    },
  );

  test('the writer instructions ask for kind and category', () {
    expect(timelineEntryInstructions, contains('"kind"'));
    expect(timelineEntryInstructions, contains('"category"'));
    expect(timelineEntryInstructions, contains('attention'));
  });
}
