import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/join_settings.dart';

// 14 §3.3, 11 §10.1: the settings that differ when the phone joins a Space.

void main() {
  test('only settings both sides have, and that differ, are rows', () {
    expect(
      joinSettingDifferences(
        {'user_name': '阿林', 'quiet_hours': '22-7'},
        {'user_name': '阿林'},
        'zh',
      ),
      isEmpty,
    );
    // The Space has no assistant yet: the phone's simply goes in.
    expect(
      joinSettingDifferences(
        {'user_name': null},
        {
          'user_name': '小林',
          'assistant_name': '芽芽',
          'persona': {'style': 's', 'preset': 'sprig'},
        },
        'zh',
      ),
      isEmpty,
    );
    final rows = joinSettingDifferences(
      {
        'user_name': '阿林',
        'assistant_name': '诺诺',
        'persona': {'style': 'calm', 'preset': 'nova', 'strength': 2},
      },
      {
        'user_name': '小林',
        'assistant_name': '芽芽',
        'persona': {'style': 'bright', 'preset': 'sprig'},
      },
      'zh',
    );
    expect(rows.map((r) => (r.key, r.label, r.space, r.phone)), [
      ('setting:user_name', '你的称呼', '阿林', '小林'),
      ('setting:assistant', '助手形象', '诺诺', '芽芽'),
    ]);
    expect(rows.map((r) => r.keys), [
      ['user_name'],
      ['assistant_name', 'persona'],
    ]);
    // Same name, another template: the template tells them apart.
    final same = joinSettingDifferences(
      {
        'assistant_name': 'Nova',
        'persona': {'style': 'a', 'preset': 'mallow'},
      },
      {
        'assistant_name': 'Nova',
        'persona': {'style': 'b', 'preset': 'sprig'},
      },
      'en',
    );
    expect(same.single.space, 'Nova · Mallow');
    expect(same.single.phone, 'Nova · Sprig');
    // Unset is the default assistant, named in the language on screen.
    final zh = joinSettingDifferences(
      {'assistant_name': '芽芽'},
      {
        'assistant_name': null,
        'persona': {'style': 'x'},
      },
      'zh',
    );
    expect(zh.single.phone, '诺诺');
  });
}
