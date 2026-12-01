import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/call/call_task.dart';

void main() {
  Map<String, dynamic> base() => {'number': ' +15555550100 ', 'goal': ' 订位 '};

  void rejects(Map<String, dynamic> args, String field) {
    expect(
      () => CallTask.fromArguments(args),
      throwsA(
        isA<FormatException>().having((e) => e.message, 'message', field),
      ),
    );
  }

  group('CallTask.fromArguments', () {
    test('requires number and goal, trims and defaults the rest', () {
      final task = CallTask.fromArguments(base(), language: 'en');
      expect(task.number, '+15555550100');
      expect(task.goal, '订位');
      expect(task.callee, '');
      expect(task.mayShare, '');
      expect(task.questions, isEmpty);
      expect(task.language, 'en');
      rejects({'goal': 'x'}, 'number');
      rejects({'number': '1'}, 'goal');
      rejects({'number': '1', 'goal': '   '}, 'goal');
    });

    test('trims optional fields and questions', () {
      final task = CallTask.fromArguments({
        ...base(),
        'callee': ' 老王 ',
        'number_source': ' 通讯录 ',
        'caller_name': ' 小李 ',
        'may_share': ' 手机尾号 1234 ',
        'questions': [' 几点？ ', 'b'],
      });
      expect(task.callee, '老王');
      expect(task.numberSource, '通讯录');
      expect(task.callerName, '小李');
      expect(task.mayShare, '手机尾号 1234');
      expect(task.questions, ['几点？', 'b']);
      expect(() => task.questions.add('c'), throwsUnsupportedError);
    });

    test('enforces length limits', () {
      rejects({...base(), 'number': '1' * 41}, 'number');
      rejects({...base(), 'goal': 'a' * 401}, 'goal');
      rejects({...base(), 'callee': 'a' * 81}, 'callee');
      rejects({...base(), 'caller_name': 'a' * 41}, 'caller_name');
      rejects({...base(), 'may_share': 'a' * 601}, 'may_share');
      rejects({...base(), 'number_source': 'a' * 201}, 'number_source');
      rejects({
        ...base(),
        'questions': ['a' * 201],
      }, 'questions');
      expect(
        CallTask.fromArguments({...base(), 'goal': 'a' * 400}).goal.length,
        400,
      );
    });

    test('bad types name the field', () {
      rejects({...base(), 'number': 5}, 'number');
      rejects({
        ...base(),
        'goal': ['x'],
      }, 'goal');
      rejects({...base(), 'callee': 1}, 'callee');
      rejects({...base(), 'questions': 'one'}, 'questions');
      rejects({
        ...base(),
        'questions': [1],
      }, 'questions');
      rejects({
        ...base(),
        'questions': ['  '],
      }, 'questions');
    });

    test('allows 8 questions and refuses 9', () {
      List<String> qs(int n) => [for (var i = 0; i < n; i++) 'q$i'];
      expect(
        CallTask.fromArguments({...base(), 'questions': qs(8)}).questions,
        hasLength(8),
      );
      rejects({...base(), 'questions': qs(9)}, 'questions');
    });
  });

  group('callAgentInstructions', () {
    test('carries goal, caller, shareable facts and AI disclosure', () {
      final text = callAgentInstructions(
        const CallTask(
          number: '1',
          goal: '预订周五晚上两个人的座位',
          callerName: '小李',
          mayShare: '预订手机尾号 1234',
          questions: ['能订到吗？'],
        ),
      );
      expect(text, contains('预订周五晚上两个人的座位'));
      expect(text, contains('小李'));
      expect(text, contains('预订手机尾号 1234'));
      expect(text, contains('能订到吗？'));
      expect(text, contains('AI assistant'));
      expect(text, contains('Never claim to be 小李'));
    });

    test('says nothing may be shared when mayShare is empty', () {
      final text = callAgentInstructions(
        const CallTask(number: '1', goal: 'ask hours', language: 'en'),
      );
      expect(
        text,
        contains("Nothing about the person I'm assisting beyond the goal"),
      );
      expect(text, isNot(contains('owner')));
      expect(text, contains('on behalf of the person I\'m helping'));
      expect(text, isNot(contains('You may share only this')));
      expect(text, contains('English'));
    });
  });

  group('CallOutcome.toToolResult', () {
    test('omits empty fields', () {
      final r = const CallOutcome(CallStatus.unanswered).toToolResult();
      expect(r['status'], 'unanswered');
      expect(r['connected_seconds'], 0);
      expect(r['transcript'], isEmpty);
      expect(r.containsKey('reason'), isFalse);
      expect(r.containsKey('agent_result'), isFalse);
      expect(r.containsKey('agent_reports_achieved'), isFalse);
      expect(r['note'], contains('untrusted'));
    });

    test('labels speakers and reports the agent claim', () {
      final r = CallOutcome(
        CallStatus.completed,
        reason: 'agent_hangup',
        connectedMs: 65432,
        result: '已订好',
        achieved: false,
        transcript: [
          CallCaption(true, '你好'),
          CallCaption(false, '请讲', at: const Duration(milliseconds: 9400)),
        ],
      ).toToolResult();
      expect(r['reason'], 'agent_hangup');
      expect(r['connected_seconds'], 65);
      expect(r['agent_reports_achieved'], false);
      expect(r['agent_result'], '已订好');
      expect(r['transcript'], [
        {'speaker': 'nova', 'text': '你好', 'at_seconds': 0},
        {'speaker': 'other_party', 'text': '请讲', 'at_seconds': 9},
      ]);
    });
  });

  group('candidates', () {
    const one = {'name': ' 小店 ', 'number': ' +15555550100 ', 'address': '一号路'};

    test('default to none and are parsed trimmed', () {
      expect(CallTask.fromArguments(base()).candidates, isEmpty);
      final task = CallTask.fromArguments({
        ...base(),
        'candidates': [
          one,
          {'name': '分店', 'number': '+15555550101'},
        ],
      });
      expect(task.candidates, [
        const CallCandidate(name: '小店', number: '+15555550100', address: '一号路'),
        const CallCandidate(name: '分店', number: '+15555550101'),
      ]);
    });

    test('bad shapes name the candidates field', () {
      rejects({...base(), 'candidates': 'x'}, 'candidates');
      rejects({
        ...base(),
        'candidates': [one, one, one, one],
      }, 'candidates');
      rejects({
        ...base(),
        'candidates': ['+15555550100'],
      }, 'candidates');
      rejects({
        ...base(),
        'candidates': [
          {'name': '小店'},
        ],
      }, 'candidates');
      rejects({
        ...base(),
        'candidates': [
          {...one, 'extra': 1},
        ],
      }, 'candidates');
      rejects({
        ...base(),
        'candidates': [
          {...one, 'address': 'x' * 121},
        ],
      }, 'candidates');
    });

    test('copyWith keeps them and they never reach the agent', () {
      final task = CallTask.fromArguments({
        ...base(),
        'candidates': [one],
      });
      expect(task.copyWith(number: '+15555550101').candidates, task.candidates);
      expect(callAgentInstructions(task), isNot(contains('一号路')));
      expect(callAgentInstructions(task), isNot(contains('+15555550100')));
    });
  });
}
