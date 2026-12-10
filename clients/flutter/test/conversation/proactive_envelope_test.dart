import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/conversation/proactive_envelope.dart';

void main() {
  final cases =
      jsonDecode(
            File(
              '../../tests/fixtures/proactive-envelope/v1/cases.json',
            ).readAsStringSync(),
          )
          as Map;

  group('shared envelope vectors', () {
    for (final (i, value) in (cases['valid'] as List).indexed) {
      test('valid #$i', () => expect(validProactiveEnvelope(value), isTrue));
    }
    for (final c in (cases['invalid'] as List).cast<Map>()) {
      test('invalid: ${c['case']}', () {
        expect(validProactiveEnvelope(c['value']), isFalse);
      });
    }
  });

  test('v is any JSON number equal to 1, as in the runtime schema', () {
    Map env(Object? v) => {
      'v': v,
      'kind': 'task_result',
      'source': {'type': 'schedule', 'id': 's'},
      'admission': 'exempt',
      'urgency': 'normal',
    };
    expect(validProactiveEnvelope(env(1)), isTrue);
    expect(validProactiveEnvelope(env(1.0)), isTrue);
    expect(
      validProactiveEnvelope(
        jsonDecode(
          '{"v":1e0,"kind":"task_result",'
          '"source":{"type":"schedule","id":"s"},"admission":"exempt",'
          '"urgency":"normal"}',
        ),
      ),
      isTrue,
    );
    expect(validProactiveEnvelope(env(1.5)), isFalse);
    expect(validProactiveEnvelope(env(2)), isFalse);
    expect(validProactiveEnvelope(env('1')), isFalse);
    expect(validProactiveEnvelope(env(null)), isFalse);
  });

  test('group is an optional string of 1 to 128 characters', () {
    Map env(Object? group) => {
      'v': 1,
      'kind': 'news',
      'source': {'type': 'news', 'id': 's'},
      'admission': 'gated',
      'urgency': 'normal',
      'group': group,
    };
    expect(validProactiveEnvelope(env('morning')), isTrue);
    expect(validProactiveEnvelope(env('g' * 128)), isTrue);
    expect(validProactiveEnvelope(env('')), isFalse);
    expect(validProactiveEnvelope(env('g' * 129)), isFalse);
    expect(validProactiveEnvelope(env(7)), isFalse);
    expect(validProactiveEnvelope(env(null)), isFalse);
    expect(validProactiveEnvelope(env(['morning'])), isFalse);
  });

  test('digest is neither a kind nor a source type', () {
    Map env({String kind = 'news', String type = 'news'}) => {
      'v': 1,
      'kind': kind,
      'source': {'type': type, 'id': 's'},
      'admission': 'gated',
      'urgency': 'normal',
    };
    expect(validProactiveEnvelope(env()), isTrue);
    expect(validProactiveEnvelope(env(kind: 'digest')), isFalse);
    expect(validProactiveEnvelope(env(type: 'digest')), isFalse);
  });

  test('source label names the type and the optional title', () {
    Map env(Map source) => {'source': source};
    final withTitle = env({'type': 'schedule', 'id': 's', 'title': '晨报'});
    expect(proactiveSourceLabel(withTitle, 'zh'), '定时任务：晨报');
    expect(proactiveSourceLabel(withTitle, 'en'), 'Schedule: 晨报');
    // A bracketed aside is left to the message.
    expect(
      shortSourceTitle('每天 7:30 的英语小课（3 个地道表达 + 1 道一句话小测）'),
      '每天 7:30 的英语小课',
    );
    expect(shortSourceTitle('Daily brief (news + weather)'), 'Daily brief');
    expect(shortSourceTitle('（草稿）'), '（草稿）');
    final bare = env({'type': 'space_task', 'id': 't'});
    expect(proactiveSourceLabel(bare, 'zh'), '空间任务');
    expect(proactiveSourceLabel(bare, 'en'), 'Space task');
  });
}
