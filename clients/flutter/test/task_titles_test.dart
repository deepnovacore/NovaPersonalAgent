import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/conversation/task_titles.dart';

void main() {
  test('reads the JSON answer', () {
    expect(cleanTaskTitle('{"title":"试调一个只读 MCP 工具"}', 'zh'), '试调一个只读 MCP 工具');
  });
  test('plain text, quotes, prefix and final punctuation are cleaned', () {
    expect(cleanTaskTitle('标题：「寄回快递」。', 'zh'), '寄回快递');
    expect(
      cleanTaskTitle('"Return the parcel."\nmore', 'en'),
      'Return the parcel',
    );
  });
  test('long titles are clipped and empty ones are dropped', () {
    expect(cleanTaskTitle('一二三四五六七八九十一二三四', 'zh')!.runes.length, 14);
    expect(cleanTaskTitle('  ', 'zh'), isNull);
    expect(cleanTaskTitle('{"title":""}', 'zh'), isNull);
  });
  test('the prompt carries the opening exchange', () {
    final m = taskTitleMessages(request: '加个待办', reply: '好', language: 'zh');
    expect(m.last['content'], contains('加个待办'));
    expect(m.first['content'], contains('JSON'));
  });
}
