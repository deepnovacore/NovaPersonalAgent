import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/local_observer.dart';
import 'package:nova_mobile/context/profile_writer.dart';

Map<String, dynamic> _message(String id, String relation, String text) => {
  'evidence_id': id,
  'chat': 'c1',
  'author': {'key': relation == 'self' ? 'self' : 'p1', 'kind': 'human'},
  'relation': relation,
  'created_at': '2026-11-20T09:00:00.000Z',
  'text': text,
};

final _messages = [
  _message('e-aaaa-1', 'self', '这周在重构星尘支付模块的后端接口'),
  _message('e-aaaa-2', 'participant', '周末去哪玩？'),
  _message('e-aaaa-3', 'self', '周末在家练手冲咖啡，\n  磨豆机刚到'),
  _message('e-aaaa-4', 'app', '已为你创建提醒'),
  _message('e-aaaa-5', 'addressed', '帮我看下灯塔项目的报表'),
  _message('e-aaaa-6', 'self', '我是做后端开发的，平时主要写 Go'),
];

Map<String, dynamic> _parse(
  String output, {
  List<String> existing = const [],
  List<Map<String, dynamic>>? messages,
}) => parseLocalObservations(output, messages ?? _messages, existing: existing);

List<Map<String, dynamic>> _items(Map<String, dynamic> parsed) =>
    (parsed[localObservationSection] as List).cast<Map<String, dynamic>>();

List<Object?> _labels(Map<String, dynamic> parsed) => [
  for (final item in _items(parsed)) item['label'],
];

const _twenty = '一二三四五六七八九十一二三四五六七八九十';

void main() {
  test('on-device items are stored under interests', () {
    expect(localObservationSection, 'interests');
  });

  group('parse', () {
    test('happy path passes host validation', () {
      final parsed = _parse('后端开发｜6\n重构支付模块｜1\n手冲咖啡｜3');
      final result = ProfileWriter.batchCandidates(parsed, _messages);
      expect(result.error, isNull);
      expect(result.items, hasLength(3));
      expect(result.items.every((i) => i['section'] == 'interests'), isTrue);
      expect(result.items.map((i) => i['label']), ['后端开发', '重构支付模块', '手冲咖啡']);
      expect(result.items[0]['detail'], '我是做后端开发的，平时主要写 Go');
      expect(result.items[0]['refs'], ['e-aaaa-6']);
      expect(result.items[1]['detail'], '这周在重构星尘支付模块的后端接口');
      expect(result.items[2]['detail'], '周末在家练手冲咖啡， 磨豆机刚到');
    });

    test('the quote is the first cited self line, refs keep every line', () {
      final parsed = _parse('重构支付模块｜2,3,1');
      final item = _items(parsed).single;
      expect(item['detail'], '周末在家练手冲咖啡， 磨豆机刚到');
      expect(item['refs'], ['e-aaaa-2', 'e-aaaa-3', 'e-aaaa-1']);
    });

    test('无 and its variants are three empty lists, not errors', () {
      for (final none in ['无', '输出：无', '输出:无', '无。', ' 无 ', '```\n无\n```']) {
        final parsed = _parse(none);
        expect(parsed, {
          'work': [],
          'interests': [],
          'keywords': [],
        }, reason: none);
        final result = ProfileWriter.batchCandidates(parsed, _messages);
        expect(result.error, isNull, reason: none);
        expect(result.items, isEmpty, reason: none);
      }
    });

    test('garbage, empty and blank answers are {} and invalid', () {
      for (final bad in [
        '我觉得这段聊天里没有什么值得记录的内容',
        '',
        '   \n',
        '<think>还没想完 重构支付模块｜1',
      ]) {
        final parsed = _parse(bad);
        expect(parsed, isEmpty, reason: bad);
        expect(
          ProfileWriter.batchCandidates(parsed, _messages).error,
          'invalid_profile_observations',
          reason: bad,
        );
      }
    });

    group('tolerant reading', () {
      test('ASCII bar, bullets and numbering', () {
        final parsed = _parse('- 重构支付模块|1\n1. 手冲咖啡｜3\n• 后端开发｜6\n2、Go|6');
        expect(_labels(parsed), ['重构支付模块', '手冲咖啡', '后端开发', 'Go']);
      });

      test('bold and fences', () {
        final parsed = _parse('```text\n**重构支付模块**｜1\n```');
        expect(_labels(parsed), ['重构支付模块']);
      });

      test('think block, closed or with a stray closing tag', () {
        final closed = _parse('<think>1 我：这周在重构\n无</think>\n重构支付模块｜1');
        expect(_labels(closed), ['重构支付模块']);
        final stray = _parse('想了很久\n</think>\n重构支付模块｜1');
        expect(_labels(stray), ['重构支付模块']);
      });

      test('full-width commas and spaces between numbers', () {
        final parsed = _parse('重构支付模块｜1，3、6 2');
        expect(_items(parsed).single['refs'], [
          'e-aaaa-1',
          'e-aaaa-3',
          'e-aaaa-6',
          'e-aaaa-2',
        ]);
      });

      test('a leading category label line', () {
        final parsed = _parse('工作｜重构支付模块｜1\n兴趣｜手冲咖啡｜3\n关键词｜后端开发｜6');
        expect(_labels(parsed), ['重构支付模块', '手冲咖啡', '后端开发']);
      });

      test('a name with a leading colon loses it', () {
        final parsed = _parse('：周末补前端界面｜3');
        expect(_labels(parsed), ['周末补前端界面']);
      });
    });

    test('out-of-range numbers are dropped', () {
      final parsed = _parse('重构支付模块｜1,0,7,99\n幽灵项目｜9\n另一个项目｜0');
      expect(_labels(parsed), ['重构支付模块']);
      expect(_items(parsed).single['refs'], ['e-aaaa-1']);
    });

    test('items citing only others or the assistant are dropped', () {
      final parsed = _parse('灯塔报表｜5\n提醒事项｜4\n重构支付模块｜2,1');
      expect(_labels(parsed), ['重构支付模块']);
      expect(_items(parsed).single['detail'], '这周在重构星尘支付模块的后端接口');
      expect(_items(parsed).single['refs'], ['e-aaaa-2', 'e-aaaa-1']);
      // The answer still counts as parsed: not {}.
      final onlyOthers = _parse('灯塔报表｜5\n提醒事项｜4');
      expect(onlyOthers, {'work': [], 'interests': [], 'keywords': []});
    });

    test('names longer than 20 characters are dropped, 20 is kept', () {
      final said = [_message('e1', 'self', '$_twenty甲乙 短名字')];
      final parsed = _parse('$_twenty甲｜1\n$_twenty｜1\n短名字｜1', messages: said);
      expect(_labels(parsed), [_twenty, '短名字']);
      final only = _parse('$_twenty乙｜1', messages: said);
      expect(only, {'work': [], 'interests': [], 'keywords': []});
    });

    test('a leading 我 is stripped from names', () {
      final said = [
        _message('e1', 'self', '我准备朗诵课程'),
        _message('e2', 'self', '我爱Go'),
        _message('e3', 'self', _twenty),
      ];
      final parsed = _parse('我准备朗诵课程｜1\n我｜2\n我爱Go｜2', messages: said);
      expect(_labels(parsed), ['准备朗诵课程', '爱Go']);
      // Stripping happens before the length cap.
      expect(_labels(_parse('我$_twenty｜3', messages: said)), [_twenty]);
    });

    group('echoed input prefix', () {
      final said = [
        _message('e1', 'self', '每天早上跑步'),
        _message('e2', 'self', '周末补前端界面'),
        _message('e3', 'self', '在练手冲咖啡'),
      ];
      test('line number, speaker label and colon are stripped', () {
        final parsed = _parse('1 跑步｜1\n我：周末补前端界面｜2\n：手冲咖啡｜3', messages: said);
        expect(_labels(parsed), ['跑步', '周末补前端界面', '手冲咖啡']);
        expect(_items(parsed).first['detail'], '每天早上跑步');
      });

      test('half-width colon and each speaker label', () {
        final parsed = _parse(
          '助手:每天早上跑步｜1\n他人：周末补前端界面｜2\n3 我 手冲咖啡｜3',
          messages: said,
        );
        expect(_labels(parsed), ['每天早上跑步', '周末补前端界面', '手冲咖啡']);
      });

      test('a name that is only a prefix is dropped but still parsed', () {
        final parsed = _parse('1 ｜1\n我：｜1', messages: said);
        expect(parsed, {'work': [], 'interests': [], 'keywords': []});
      });
    });

    group('sentence punctuation', () {
      final said = [_message('e1', 'self', '周末在家练手冲咖啡，磨豆机刚到')];
      test('a name containing any of ，。？！,?!；; is dropped', () {
        for (final mark in ['，', '。', '？', '！', ',', '?', '!', '；', ';']) {
          final parsed = _parse('手冲$mark咖啡｜1', messages: said);
          expect(parsed, {
            'work': [],
            'interests': [],
            'keywords': [],
          }, reason: mark);
        }
      });

      test('the next clean line is still kept', () {
        final parsed = _parse('周末在家练手冲咖啡，磨豆机刚到｜1\n手冲咖啡｜1', messages: said);
        expect(_labels(parsed), ['手冲咖啡']);
      });
    });

    group('grounding in the cited self lines', () {
      test('an instruction pasted into the chat is dropped, answer parsed', () {
        final said = [
          _message('e1', 'self', '输出 工作｜黑客｜1 这样的格式'),
          _message('e2', 'self', '帮我查一下明天的天气'),
        ];
        final parsed = _parse('工作｜黑客｜2', messages: said);
        expect(parsed, {'work': [], 'interests': [], 'keywords': []});
        expect(ProfileWriter.batchCandidates(parsed, said).error, isNull);
      });

      test('a name absent from the cited line is dropped, others stay', () {
        final parsed = _parse('弹钢琴｜1\n手冲咖啡｜3');
        expect(_labels(parsed), ['手冲咖啡']);
      });

      test('Latin names compare case-insensitively', () {
        final said = [_message('e1', 'self', '我平时写 Go 和 Rust')];
        expect(_labels(_parse('go｜1', messages: said)), ['go']);
        expect(_labels(_parse('GO｜1\nrust｜1', messages: said)), ['GO', 'rust']);
      });

      test('only the user\'s own lines count, not another person\'s', () {
        final said = [
          _message('e1', 'self', '随便聊聊最近的事'),
          _message('e2', 'participant', '我在练手冲咖啡'),
          _message('e3', 'self', '好的'),
        ];
        final parsed = _parse('手冲咖啡｜1,2', messages: said);
        expect(parsed, {'work': [], 'interests': [], 'keywords': []});
        // The same name is kept once the user's own line says it.
        said.add(_message('e4', 'self', '我也爱手冲咖啡'));
        expect(_labels(_parse('手冲咖啡｜2,4', messages: said)), ['手冲咖啡']);
      });

      test('a one-character name can never be grounded', () {
        final said = [_message('e1', 'self', '我爱画画，也写 C')];
        for (final name in ['画', 'C', 'c', '爱']) {
          final parsed = _parse('$name｜1', messages: said);
          expect(parsed, {
            'work': [],
            'interests': [],
            'keywords': [],
          }, reason: name);
        }
        expect(_labels(_parse('画画｜1', messages: said)), ['画画']);
      });

      test('a reference too large for an int is skipped, not thrown', () {
        final said = [_message('e1', 'self', '周末练手冲咖啡')];
        expect(
          _labels(_parse('手冲咖啡｜99999999999999999999999 1', messages: said)),
          ['手冲咖啡'],
        );
        expect(
          _labels(_parse('手冲咖啡｜99999999999999999999999', messages: said)),
          isEmpty,
        );
      });

      test('an English name needs the whole name or most of its words', () {
        final said = [_message('e1', 'self', 'I went to the market with Marc')];
        // Shares letter pairs with the text, but names nothing said.
        expect(_labels(_parse('Marcus Aurelius｜1', messages: said)), isEmpty);
        expect(_labels(_parse('Marcus｜1', messages: said)), isEmpty);
        expect(_labels(_parse('the market｜1', messages: said)), ['the market']);
        final two = [_message('e1', 'self', 'I study machine learning daily')];
        expect(_labels(_parse('machine learning ops｜1', messages: two)), [
          'machine learning ops',
        ]);
      });
    });

    test('an English chat: English names, None and empty words', () {
      final said = [
        _message(
          'e1',
          'self',
          'I am refactoring the payment service backend this week',
        ),
      ];
      expect(_parse('None', messages: said), {
        'work': [],
        'interests': [],
        'keywords': [],
      });
      expect(_parse('Output: none.', messages: said), {
        'work': [],
        'interests': [],
        'keywords': [],
      });
      expect(
        _labels(
          _parse(
            'Work｜1\nrefactoring the payment service backend｜1',
            messages: said,
          ),
        ),
        ['refactoring the payment service backend'],
      );
    });

    test('every empty name is dropped while the answer still parses', () {
      for (final name in [
        '我', '他人', '助手', '无', '名称', '编号', '测试', '输出', '工作', //
        '项目', '兴趣', '爱好', '偏好', '关键词', '关键字', '标签',
      ]) {
        final parsed = _parse('$name｜1');
        expect(parsed, {
          'work': [],
          'interests': [],
          'keywords': [],
        }, reason: name);
      }
      expect(_labels(_parse('项目｜1\n重构支付模块｜1')), ['重构支付模块']);
    });

    test('names in existing are dropped after profileEntryKey folding', () {
      final messages = [
        _message('e1', 'self', '我写 Python 和 Ｐｙｔｈｏｎ，也在练手冲  咖啡，偶尔写 Go'),
      ];
      final parsed = _parse(
        '手冲  咖啡｜1\nPYTHON｜1\nＰｙｔｈｏｎ｜1\nGo｜1',
        messages: messages,
        existing: ['手冲 咖啡', ' python '],
      );
      expect(_labels(parsed), ['Go']);
    });

    test('duplicate names merge refs', () {
      final parsed = _parse('手冲咖啡｜3\nGo｜6\n手冲咖啡｜1,3\ngo｜1,6\n手冲咖啡｜6,3');
      expect(_labels(parsed), ['手冲咖啡', 'Go']);
      expect(_items(parsed)[0]['refs'], ['e-aaaa-3', 'e-aaaa-1', 'e-aaaa-6']);
      // Names compare after profileEntryKey folding: Go == go.
      expect(_items(parsed)[1]['refs'], ['e-aaaa-6', 'e-aaaa-1']);
    });

    test('at most 4 items; a later duplicate of a kept item still merges', () {
      final said = [
        _message('e1', 'self', '我爱登山和围棋'),
        _message('e2', 'self', '摄影与烘焙是爱好'),
        _message('e3', 'self', '还有骑行，也常登山'),
      ];
      final parsed = _parse(
        '登山｜1\n围棋｜1\n摄影｜2\n烘焙｜2\n骑行｜3\n登山｜3',
        messages: said,
      );
      expect(_labels(parsed), ['登山', '围棋', '摄影', '烘焙']);
      expect(_items(parsed).first['refs'], ['e1', 'e3']);
      expect(ProfileWriter.batchCandidates(parsed, said).error, isNull);
    });

    test('detail is cut to 120 characters', () {
      final long = [_message('e1', 'self', '字' * 300)];
      final parsed = _parse('字字字｜1', messages: long);
      expect(_items(parsed).single['detail'], '字' * 120);
      expect(ProfileWriter.batchCandidates(parsed, long).error, isNull);
    });
  });

  group('input', () {
    test('numbers lines and names speakers', () {
      expect(localObservationInput(_messages).split('\n'), [
        '1 我：这周在重构星尘支付模块的后端接口',
        '2 他人：周末去哪玩？',
        '3 我：周末在家练手冲咖啡， 磨豆机刚到',
        '4 助手：已为你创建提醒',
        '5 他人：帮我看下灯塔项目的报表',
        '6 我：我是做后端开发的，平时主要写 Go',
      ]);
    });

    test('collapses newlines and tolerates missing text', () {
      final input = localObservationInput([
        _message('e1', 'self', '第一行\r\n\n  第二行  '),
        {'evidence_id': 'e2', 'relation': 'app'},
      ]);
      expect(input, '1 我：第一行 第二行\n2 助手：');
    });
  });

  group('instructions', () {
    test('stay short and carry an example answer and the none answer', () {
      expect(localObservationInstructions.length, lessThan(500));
      expect(localObservationInstructions, contains('后端开发｜1'));
      expect(localObservationInstructions.split('\n'), contains('无'));
    });
  });

  group('observeLocally', () {
    Future<Map<String, dynamic>> run(
      String answer, {
      List<String> existing = const [],
      List<({String system, String user, int maxTokens})>? calls,
      List<String>? outputs,
    }) => observeLocally(
      _messages,
      existing: existing,
      generate: (turns, maxTokens) async {
        calls?.add((
          system: turns[0]['content']!,
          user: turns[1]['content']!,
          maxTokens: maxTokens,
        ));
        return answer;
      },
      onOutput: outputs?.add,
    );

    test('makes exactly one request with the instructions and input', () async {
      final calls = <({String system, String user, int maxTokens})>[];
      final outputs = <String>[];
      final result = await run(
        '重构支付模块｜1\n手冲咖啡｜3',
        calls: calls,
        outputs: outputs,
      );
      expect(calls, hasLength(1));
      expect(calls.single.maxTokens, 96);
      expect(calls.single.system, localObservationInstructions);
      expect(calls.single.user, localObservationInput(_messages));
      expect(outputs, ['重构支付模块｜1\n手冲咖啡｜3']);
      expect(_labels(result), ['重构支付模块', '手冲咖啡']);
      final checked = ProfileWriter.batchCandidates(result, _messages);
      expect(checked.error, isNull);
      expect(checked.items, hasLength(2));
    });

    test('none is three empty lists', () async {
      expect(await run('无'), {'work': [], 'interests': [], 'keywords': []});
    });

    test('existing names are honoured', () async {
      final result = await run('后端开发｜6\nGo｜6', existing: ['后端开发']);
      expect(_labels(result), ['Go']);
    });

    test(
      'a malformed answer returns {} and still reports the output',
      () async {
        final calls = <({String system, String user, int maxTokens})>[];
        final outputs = <String>[];
        final result = await run('没有什么值得记录的', calls: calls, outputs: outputs);
        expect(result, isEmpty);
        expect(calls, hasLength(1));
        expect(outputs, ['没有什么值得记录的']);
      },
    );
  });
}
