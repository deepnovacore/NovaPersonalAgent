import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/markdown_plain.dart';

void main() {
  test('markdown marks drop, the words stay', () {
    final plain = markdownPlain(
      '# 标题\n\n- **一**\n- [链接](https://x.y)\n\n'
      '| a | b |\n|---|---|\n| 1 | 2 |\n\n```\ncode\n```\n用 `ls`',
    );
    for (final word in ['标题', '一', '链接', 'a b', '1 2', '用 ls']) {
      expect(plain, contains(word));
    }
    for (final mark in ['#', '**', '`', '|', '---', 'https', 'code']) {
      expect(plain, isNot(contains(mark)));
    }
  });
}
