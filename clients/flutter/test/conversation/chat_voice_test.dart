import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/conversation/chat_voice.dart';

const report =
    '我是芽芽。已查看港股互联网股票的最新价格并做了买入时机分析，报告写入 港股互联网行情与买入时机_2026-12-12.md。\n'
    '一、最新价格（事实）行情来自腾讯行情源，延迟约 15 分钟，非官方数据。最新为 2026-12-11 16:08 收盘价，traded_today=false。\n'
    '| 美团 03690 | 71.90 | +6.13% |\n'
    '| 腾讯 00700 | 347.20 | -0.63% |\n'
    '二、买入时机：美团放量突破，可小仓位分批买入；腾讯等回调。';

const good =
    '昨天收盘的数（行情延迟约 15 分钟）：美团涨了 6.13%，收在 71.90；腾讯小跌到 347.20。美团像是要往上走，可以考虑小仓位分批，只是参考，不构成投资建议。完整表格在任务里～';

ChatVoiceInput input() =>
    const ChatVoiceInput(source: 'schedule', title: '港股盯盘', report: report);

void main() {
  test('the guard matches the runtime', () {
    expect(checkChatVoice(report, good), isNull);
    expect(checkChatVoice(report, '覆盖说明：$good'), 'report_language');
    expect(checkChatVoice(report, '我是芽芽。$good'), 'report_language');
    expect(
      checkChatVoice(report, good.replaceAll('71.90', '72.90')),
      'number_not_in_report',
    );
    expect(
      checkChatVoice(report, '美团涨了 6.13%，收在 71.90，只是参考，不构成投资建议。'),
      'staleness_dropped',
    );
    expect(
      checkChatVoice(report, '昨天收盘：美团涨了 6.13%，收在 71.90，可以小仓位分批买。'),
      'risk_dropped',
    );
    expect(checkChatVoice(report, '$good要不要？还是等等？'), 'too_many_questions');
    expect(
      checkChatVoice(
        '今天的 3 个表达：call it a day、touch base、on the same page。',
        '早～今天学 call it a day、touch base、on the same page。小测：“我们今天就到这吧”用英文怎么说？',
      ),
      isNull,
    );
  });

  test('chatVoice falls back on failures and strips a code fence', () async {
    expect(await chatVoice(input(), null), isNull);
    expect(await chatVoice(input(), (_, _) async => throw 'arrears'), isNull);
    expect(
      await chatVoice(input(), (_, _) async => 'traded_today=false 71.90'),
      isNull,
    );
    expect(await chatVoice(input(), (_, _) async => '```\n$good\n```'), good);
  });

  test('the prompt carries persona, intent, recent turns and the report', () {
    final (system, prompt) = chatVoicePrompt(
      const ChatVoiceInput(
        source: 'schedule',
        title: '英语小课',
        report: '3 个表达',
        intent: '每天 7:30 当我的英语老师',
        persona: '<style>芽芽</style>',
        recent: [('user', '早'), ('assistant', '早呀')],
      ),
    );
    expect(system, contains('直接上课'));
    expect(prompt, contains('＜style＞芽芽'));
    expect(prompt, contains('<intent>\n每天 7:30'));
    expect(prompt, contains('用户: 早\n你: 早呀'));
    expect(prompt, contains('<report>\n3 个表达'));
  });

  test(
    'the fallback writer tries the next writer when the first fails',
    () async {
      const input = ChatVoiceInput(source: 'schedule', title: 't', report: 'r');
      final writer = fallbackChatVoiceWriter(
        (_, _) async => throw StateError('gateway'),
        (_, budget) async => 'local ${budget > Duration.zero}',
      );
      expect(await writer(input, const Duration(seconds: 5)), 'local true');
      final first = fallbackChatVoiceWriter(
        (_, _) async => 'gateway',
        (_, _) async => throw StateError('unused'),
      );
      expect(await first(input, const Duration(seconds: 5)), 'gateway');
    },
  );

  test('a lesson may quiz; only the closing paragraph holds one question', () {
    const lesson = '今天的表达：call it a day、touch base。7:30';
    expect(
      checkChatVoice(
        lesson,
        '早～今天学两个表达。\n\n小测：1. “收工吧”怎么说？2. “保持联系”怎么说？\n\n明天还是 7:30 吗？',
      ),
      isNull,
    );
    expect(
      checkChatVoice(lesson, '学完了。\n\n要不要加难度？还是换主题？'),
      'too_many_questions',
    );
  });

  test('English gets room; plain coverage words pass; facts are checked', () {
    const report =
        'Your travel insurance coverage starts on 2026-12-20 and costs 128.50 USD.';
    expect(
      checkChatVoice(
        report,
        'Good news: your insurance coverage starts on 2026-12-20, for 128.50 USD. ${'Enjoy the trip. ' * 50}',
      ),
      isNull,
    );
    expect(
      checkChatVoice(report, 'Coverage note: starts on 2026-12-20.'),
      'report_language',
    );
    expect(checkChatVoice('定金 １２８.５０ 元', '定金 128.50 元，记得带上。'), isNull);
    expect(
      checkChatVoice('12 月 20 日出发', '12 月 21 日出发，别忘了。'),
      'fact_not_in_report',
    );
  });
}
