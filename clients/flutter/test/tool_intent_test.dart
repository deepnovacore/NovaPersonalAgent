import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/local_models/tool_intent.dart';

void main() {
  test('tool requests are recognised', () {
    for (final text in [
      '加个待办：周五前寄回快递。然后列出我所有没做完的待办。',
      '你现在接了哪些 MCP 工具？挑一个只读的调用一次给我看。',
      '帮我在日历里建个明天下午三点的会',
      '每天早上 8 点提醒我喝水。',
      'Remind me to drink water every day at 8 am.',
      'Search today’s tech news',
    ]) {
      expect(needsTools(text), isTrue, reason: text);
    }
  });
  test('plain chat is not', () {
    for (final text in ['今天有点累', '你觉得我该换工作吗', 'How are you?']) {
      expect(needsTools(text), isFalse, reason: text);
    }
  });
}
