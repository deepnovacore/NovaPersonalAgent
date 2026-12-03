import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/persona/stage_directions.dart';

void main() {
  test('drops a whole-line full-width and ASCII parenthetical', () {
    expect(stripStageDirections('（笑了笑，轻轻晃了晃手里的虚拟水杯）'), '');
    expect(stripStageDirections('(smiles and waves)'), '');
    expect(stripStageDirections('你好\n（笑）\n今天怎么样'), '你好\n今天怎么样');
    expect(stripStageDirections('你好\n\n（笑）\n\n再见'), '你好\n\n再见');
    expect(stripStageDirections('  （点头）  '), '');
  });

  test('strips a leading parenthetical followed by text', () {
    expect(stripStageDirections('（凑近了些，语气变得有点神秘）\n其实哦'), '其实哦');
    expect(stripStageDirections('（笑）其实哦'), '其实哦');
    expect(stripStageDirections('(leans in) Actually, yes.'), 'Actually, yes.');
    expect(stripStageDirections('（笑）（挥手）你好'), '你好');
    expect(stripStageDirections('第一行\n（歪头）第二行'), '第一行\n第二行');
  });

  test('keeps ordinary inline parentheses', () {
    for (final text in [
      '周五（11/29）有会',
      '会议在 3 点（下午）开始',
      'Call me (the number is below) tomorrow',
      '好的。（笑）',
      '这个函数 f(x) 返回 1',
    ]) {
      expect(stripStageDirections(text), text);
    }
  });

  test('keeps list markers, dated or lettered openers and asides', () {
    for (final text in [
      '(1) 第一步',
      '（2）第二步',
      '(a) first',
      '（11/29）周五提醒',
      '(Note: this is an estimate) The total is 5.',
      '（注：以上为估算）总计 5 元',
      '(see below) details',
    ]) {
      expect(stripStageDirections(text), text);
    }
  });

  test('leaves fenced code and unclosed parentheses alone', () {
    const code = '说明\n```\n（笑）\nprint("a")\n```\n（笑）\n结束';
    expect(stripStageDirections(code), '说明\n```\n（笑）\nprint("a")\n```\n结束');
    expect(stripStageDirections('（笑了'), '（笑了');
    expect(stripStageDirections('没有括号'), '没有括号');
    expect(stripStageDirections(''), '');
  });

  test('nested or very long parentheticals are left alone', () {
    expect(stripStageDirections('（说话（小声）继续）你好'), '（说话（小声）继续）你好');
    final long = '（${'很长' * 50}）你好';
    expect(stripStageDirections(long), long);
  });

  test('keeps multi-line replies intact', () {
    const text = '结论：可以。\n\n- 第一点\n- 第二点（见附件）\n\n需要我继续吗？';
    expect(stripStageDirections(text), text);
  });

  test('formulas and informative English asides are never cut', () {
    expect(stripStageDirections('(x + y) * z'), '(x + y) * z');
    const appendix = 'First part.\n(see Appendix A)\nSecond part.';
    expect(stripStageDirections(appendix), appendix);
    expect(
      stripStageDirections('(Optional) Add a title.'),
      '(Optional) Add a title.',
    );
  });

  test('plain English actions still go', () {
    expect(stripStageDirections('(smiles softly)\nHere it is.'), 'Here it is.');
  });
}
