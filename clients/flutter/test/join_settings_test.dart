import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/join_settings.dart';
import 'package:nova_mobile/ui/theme.dart';

// Board C ③: the settings choice when the phone joins a Space.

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
    expect(rows.map((r) => (r.label, r.space, r.phone)), [
      ('你的称呼', '阿林', '小林'),
      ('助手形象', '诺诺', '芽芽'),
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

  const rows = <JoinSettingRow>[
    (label: '你的称呼', space: '阿林', phone: '小林'),
    (label: '助手形象', space: '诺诺', phone: '芽芽'),
  ];

  Future<bool?> ask(
    WidgetTester tester,
    List<JoinSettingRow> rows, {
    String language = 'zh',
  }) async {
    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await chooseJoinSettings(
              context,
              language: language,
              rows: rows,
            ),
            child: const Text('join'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('join'));
    await tester.pumpAndSettle();
    return result;
  }

  testWidgets('nothing differs: no sheet', (tester) async {
    final result = await ask(tester, const []);
    expect(find.text('这两处设置不一样'), findsNothing);
    expect(result, isFalse);
  });

  testWidgets('the Space\'s values are the default', (tester) async {
    late Future<bool> choice;
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => choice = chooseJoinSettings(
              context,
              language: 'zh',
              rows: rows,
            ),
            child: const Text('join'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('join'));
    await tester.pumpAndSettle();
    expect(find.text('这两处设置不一样'), findsOneWidget);
    for (final text in ['Space 里', '这部手机', '阿林', '小林', '诺诺', '芽芽']) {
      expect(find.text(text), findsOneWidget);
    }
    // Not dismissed by tapping outside: the choice is made with Continue.
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.text('这两处设置不一样'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('join.settings.continue')));
    await tester.pumpAndSettle();
    expect(find.text('这两处设置不一样'), findsNothing);
    expect(await choice, isFalse);
  });

  testWidgets('picking this phone\'s values returns them', (tester) async {
    late Future<bool> choice;
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => choice = chooseJoinSettings(
              context,
              language: 'en',
              rows: rows,
            ),
            child: const Text('join'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('join'));
    await tester.pumpAndSettle();
    expect(find.text('These settings differ'), findsOneWidget);
    await tester.tap(find.text('Use this phone’s'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('join.settings.continue')));
    await tester.pumpAndSettle();
    expect(await choice, isTrue);
  });
}
