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
        'assistant_name': 'NearSide',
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
      ('setting:assistant', '助手形象', 'NearSide', '芽芽'),
    ]);
    expect(rows.map((r) => r.keys), [
      ['user_name'],
      ['assistant_name', 'persona'],
    ]);
    // Same name, another template: the template tells them apart.
    final same = joinSettingDifferences(
      {
        'assistant_name': 'NearSide',
        'persona': {'style': 'a', 'preset': 'mallow'},
      },
      {
        'assistant_name': 'NearSide',
        'persona': {'style': 'b', 'preset': 'sprig'},
      },
      'en',
    );
    expect(same.single.space, 'NearSide · Mallow');
    expect(same.single.phone, 'NearSide · Sprig');
    // The default name on this phone was never set: the Space's applies,
    // and this phone's persona goes in where the Space has none (14 §3.3).
    expect(
      joinSettingDifferences(
        {'assistant_name': '芽芽'},
        {
          'assistant_name': null,
          'persona': {'style': 'x'},
        },
        'zh',
      ),
      isEmpty,
    );
    // Unset is the default assistant, named in the language on screen.
    final zh = joinSettingDifferences(
      {
        'assistant_name': null,
        'persona': {'style': 'y'},
      },
      {
        'assistant_name': null,
        'persona': {'style': 'x'},
      },
      'zh',
    );
    expect(zh.single.phone, 'NearSide · x');
  });

  test('quiet hours are a row when both set them differently', () {
    final rows = joinSettingDifferences(
      {
        'quiet_hours': {'start': '22:00', 'end': '08:00'},
      },
      {
        'quiet_hours': {'start': '23:00', 'end': '07:00'},
      },
      'zh',
    );
    expect(rows.map((r) => (r.key, r.label, r.space, r.phone)), [
      ('setting:quiet_hours', '免打扰', '22:00–08:00', '23:00–07:00'),
    ]);
    expect(rows.single.keys, ['quiet_hours']);
    // Key order is no difference; off on one side is not set.
    expect(
      joinSettingDifferences(
        {
          'quiet_hours': {'end': '07:00', 'start': '23:00'},
        },
        {
          'quiet_hours': {'start': '23:00', 'end': '07:00'},
        },
        'en',
      ),
      isEmpty,
    );
    expect(
      joinSettingDifferences(
        {
          'quiet_hours': {'start': '23:00', 'end': '07:00'},
        },
        {'quiet_hours': null},
        'en',
      ),
      isEmpty,
    );
  });

  test('the assistant row covers only the keys both set, never a mixture', () {
    // This phone keeps the default name (null) with its own persona: only
    // the persona is in conflict. The Space's name applies either way, so
    // both sides show it, and keeping this phone's pushes only the persona.
    final rows = joinSettingDifferences(
      {
        'assistant_name': '芽芽',
        'persona': {'style': 'calm', 'preset': 'nova'},
      },
      {
        'assistant_name': null,
        'persona': {'style': 'bright', 'preset': 'sprig'},
      },
      'en',
    );
    final row = rows.single;
    expect(row.keys, ['persona']);
    expect(row.space, '芽芽 · NearSide');
    expect(row.phone, '芽芽 · Sprig');
    // Only the name differs: the persona is the Space's whichever is kept.
    final names = joinSettingDifferences(
      {
        'assistant_name': '芽芽',
        'persona': {'style': 'calm'},
      },
      {'assistant_name': '棉棉', 'persona': null},
      'zh',
    );
    expect(names.single.keys, ['assistant_name']);
    expect((names.single.space, names.single.phone), ('芽芽', '棉棉'));
    // Fields only one kind of device keeps (strength) are no difference.
    expect(
      joinSettingDifferences(
        {
          'persona': {'style': 'calm', 'preset': 'nova'},
        },
        {
          'persona': {'style': 'calm', 'preset': 'nova', 'strength': 'strong'},
        },
        'zh',
      ),
      isEmpty,
    );
  });

  test('two styles that start alike are shown in full', () {
    final rows = joinSettingDifferences(
      {
        'persona': {'style': '温柔耐心的朋友，说话慢一点'},
      },
      {
        'persona': {'style': '温柔耐心的朋友，说话快一点'},
      },
      'zh',
    );
    expect(rows.single.space, 'NearSide · 温柔耐心的朋友，说话慢一点');
    expect(rows.single.phone, 'NearSide · 温柔耐心的朋友，说话快一点');
  });
}
