import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/personal/fact_fidelity.dart';

void main() {
  test('dates and measured numbers must come from the sources', () {
    const source = '预算3万元，11月9日交，跑了5公里，开了90分钟会';
    for (final ok in [
      '你说预算是30000元',
      '预算 ３万元 定下来了',
      '11月9日要交，你有点紧张',
      '开会开了1.5小时',
      '你跑了5公里，真好',
      '今天有 3 件事让我惦记',
      '我替你高兴',
      '',
    ]) {
      expect(factsMatchSources(ok, [source]), isTrue, reason: ok);
    }
    for (final bad in [
      '预算3元',
      '预算3千元',
      '11月10日要交',
      '2026-11-10 要交',
      '你跑了6公里',
      '开会开了2小时',
      '陪你忙了1天',
    ]) {
      expect(factsMatchSources(bad, [source]), isFalse, reason: bad);
    }
    // Ambiguous evidence errs toward keeping.
    expect(factsMatchSources('预算3元', ['']), isTrue);
    expect(factsMatchSources('2026年11月9日', [source]), isTrue);
    expect(factsMatchSources('11月24日', [source, '2026-11-24']), isTrue);
  });
}
