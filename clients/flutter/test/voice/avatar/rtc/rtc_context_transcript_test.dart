import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/voice/avatar/rtc/rtc_call_context.dart';
import 'package:nova_mobile/voice/avatar/rtc/rtc_transcript.dart';

String _msg({
  String turn = 't',
  String role = 'assistant',
  int rev = 0,
  bool fin = false,
  int i = 0,
  int n = 1,
  String text = '',
}) => jsonEncode({
  'v': 1,
  'type': 'turn',
  'turn': turn,
  'role': role,
  'rev': rev,
  'final': fin,
  'i': i,
  'n': n,
  'text': text,
});

void main() {
  group('context', () {
    test('carries persona, memory and recent turns', () {
      final body = buildRtcCallContext(
        locale: 'zh-CN',
        character: 'ces-host',
        assistantName: 'NearSide',
        persona: '温和',
        memorySummary: '喜欢咖啡',
        recentTurns: const [
          RtcContextTurn('user', '早'),
          RtcContextTurn('tool', 'x'),
          RtcContextTurn('assistant', '早上好'),
        ],
      );
      expect(body['v'], 1);
      expect(body['character'], 'ces-host');
      expect(body['persona'], {'name': 'NearSide', 'instructions': '温和'});
      final context = body['context'] as Map;
      expect(context['memory_summary'], '喜欢咖啡');
      expect(context['recent_turns'], [
        {'role': 'user', 'text': '早'},
        {'role': 'assistant', 'text': '早上好'},
      ]);
    });

    test('stays within budget, dropping old turns first', () {
      final body = buildRtcCallContext(
        locale: 'en',
        persona: 'p',
        memorySummary: 'm' * 1500,
        profile: 'q' * 3000,
        recentTurns: [
          for (var i = 0; i < 12; i++) RtcContextTurn('user', '$i' * 900),
        ],
        maxBytes: 6000,
      );
      expect(utf8.encode(jsonEncode(body)).length, lessThanOrEqualTo(6000));
      final context = body['context'] as Map;
      expect(context['memory_summary'], isNotNull);
      final turns = context['recent_turns'] as List?;
      if (turns != null) expect((turns.last as Map)['text'], startsWith('11'));
    });
  });

  group('transcript', () {
    test('reassembles chunks of a revision in any order', () {
      final a = RtcTranscriptAssembler();
      expect(a.accept(_msg(i: 1, n: 2, text: '界')), isNull);
      final turn = a.accept(_msg(i: 0, n: 2, text: '世'))!;
      expect(turn.text, '世界');
      expect(turn.isFinal, isFalse);
    });

    test('drops stale revisions and repeats of the final', () {
      final a = RtcTranscriptAssembler();
      expect(a.accept(_msg(rev: 2, text: 'abc'))!.text, 'abc');
      expect(a.accept(_msg(rev: 1, text: 'ab')), isNull);
      expect(a.accept(_msg(rev: 3, fin: true, text: 'abcd'))!.isFinal, isTrue);
      expect(a.accept(_msg(rev: 4, fin: true, text: 'abcd')), isNull);
    });

    test('user and assistant turns with the same id are apart', () {
      final a = RtcTranscriptAssembler();
      expect(a.accept(_msg(role: 'user', fin: true, text: 'u')), isNotNull);
      expect(a.accept(_msg(fin: true, text: 'n')), isNotNull);
    });

    test('ignores malformed messages', () {
      final a = RtcTranscriptAssembler();
      for (final m in [
        'not json',
        '{"v":2}',
        _msg(role: 'system'),
        _msg(i: 2, n: 2),
        _msg(n: 0),
      ]) {
        expect(a.accept(m), isNull, reason: m);
      }
    });
  });
}
