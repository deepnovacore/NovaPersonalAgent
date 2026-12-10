import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/skill_store.dart';
import 'package:nova_mobile/agent_core/skills.dart';
import 'package:nova_mobile/ui/nova_notice.dart';
import 'package:nova_mobile/ui/skills_settings_page.dart';

/// File work runs on the real event loop; let it finish, then rebuild.
/// Taps something whose handler writes files. The tap runs on the real
/// event loop, so the file work behind it finishes, then the tree rebuilds.
Future<void> tapAndSettle(WidgetTester tester, Finder finder) async {
  await tester.runAsync(() async {
    await tester.tap(finder);
    await Future<void>.delayed(const Duration(milliseconds: 150));
  });
  await tester.pumpAndSettle();
}

/// Types into one editor field; tapping it first moves the focus there.
Future<void> type(WidgetTester tester, String key, String text) async {
  final field = find.byKey(ValueKey(key));
  await tester.tap(field);
  await tester.pump();
  await tester.enterText(field, text);
}

void main() {
  late Directory dir;
  late SkillStore store;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('skills-page');
    store = SkillStore(root: () async => dir);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> open(
    WidgetTester tester, {
    String language = 'zh',
    SkillSources? sources,
  }) async {
    // An iPhone-sized screen, so the whole page is laid out.
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.runAsync(store.load);
    await tester.pumpWidget(
      MaterialApp(
        home: SkillsSettingsPage(
          store: store,
          language: language,
          sources: sources,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('first visit: two built-ins on, the one-line note, add', (
    tester,
  ) async {
    await open(tester);
    expect(find.text('工作区'), findsOneWidget);
    expect(find.text('浏览器'), findsOneWidget);
    expect(find.text('技能是 Nova 需要时才翻开的做法说明。'), findsOneWidget);
    expect(find.byKey(const ValueKey('skills.add')), findsOneWidget);
    expect(enabledSkillCount(store), 2);
  });

  testWidgets('switching the browser off says so and counts one less', (
    tester,
  ) async {
    await open(tester);
    final browser = find.byKey(const ValueKey('skill.browser'));
    await tapAndSettle(
      tester,
      find.descendant(of: browser, matching: find.byType(CupertinoSwitch)),
    );
    expect(store.isEnabled('browser'), isFalse);
    expect(find.text('关闭后 Nova 不会再用浏览器'), findsOneWidget);
    expect(enabledSkillCount(store), 1);
  });

  testWidgets('write a new skill: Save lights up, duplicates are flagged', (
    tester,
  ) async {
    await open(tester, language: 'en');
    await tester.tap(find.byKey(const ValueKey('skills.add')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Write a new one'));
    await tester.pumpAndSettle();
    TextButton save() =>
        tester.widget<TextButton>(find.byKey(const ValueKey('skill.save')));
    expect(save().onPressed, isNull);
    await type(tester, 'skill.name', 'Browser');
    await type(tester, 'skill.body', 'Do it well.');
    await tester.pump();
    expect(
      find.text('You already have a skill with this name'),
      findsOneWidget,
    );
    expect(save().onPressed, isNull);
    await type(tester, 'skill.name', 'Paper digest');
    await tester.pump();
    expect(save().onPressed, isNotNull);
    await tapAndSettle(tester, find.byKey(const ValueKey('skill.save')));
    expect(find.textContaining('Paper digest'), findsOneWidget);
    expect(find.text('Custom'), findsOneWidget);
    // The one-line note goes once there is a custom skill.
    expect(find.textContaining('A skill is a playbook'), findsNothing);
    expect(store.custom.single.description, 'Do it well');
  });

  testWidgets('a same-named folder that appeared meanwhile is named on save', (
    tester,
  ) async {
    await open(tester, language: 'en');
    await tester.tap(find.byKey(const ValueKey('skills.add')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Write a new one'));
    await tester.pumpAndSettle();
    await type(tester, 'skill.name', 'Paper digest');
    await type(tester, 'skill.body', 'Do it well.');
    await tester.pump();
    // Another app puts a skill of that name in the folder.
    final folder = Directory('${dir.path}/${skillId('Paper digest')}')
      ..createSync();
    File('${folder.path}/SKILL.md').writeAsStringSync('---\nname: x\n---\n');
    await tapAndSettle(tester, find.byKey(const ValueKey('skill.save')));
    expect(
      find.text(
        'A skill folder with this name already exists. Pick another name.',
      ),
      findsOneWidget,
    );
    // Still in the editor, nothing written over the folder.
    expect(find.byKey(const ValueKey('skill.save')), findsOneWidget);
    expect(
      File('${folder.path}/SKILL.md').readAsStringSync(),
      '---\nname: x\n---\n',
    );
    NovaFloatingNotice.dismiss();
    await tester.pumpAndSettle();
  });

  testWidgets('import prefills the editor and flags mentioned files', (
    tester,
  ) async {
    pickSkillFile = () async => (
      utf8.encode(
        '---\nname: paper-digest\ndescription: Findings first\n---\n\nRead it. Run scripts/fetch.py.',
      ),
      'SKILL.md',
    );
    await open(tester, language: 'en');
    await tester.tap(find.byKey(const ValueKey('skills.add')));
    await tester.pumpAndSettle();
    await tapAndSettle(tester, find.text('Import from Files'));
    expect(find.text('From SKILL.md'), findsOneWidget);
    expect(
      find.textContaining('scripts/fetch.py, mentioned in the text'),
      findsOneWidget,
    );
    expect(
      find.widgetWithText(CupertinoTextField, 'paper-digest'),
      findsOneWidget,
    );
  });

  testWidgets('an unreadable file leaves you on the list with a notice', (
    tester,
  ) async {
    pickSkillFile = () async => (const [0xff, 0x00, 0x01], 'photo.md');
    await open(tester, language: 'en');
    await tester.tap(find.byKey(const ValueKey('skills.add')));
    await tester.pumpAndSettle();
    await tapAndSettle(tester, find.text('Import from Files'));
    expect(
      find.text('Couldn’t read that file. Try a .md text file.'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('skills.list')), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('delete from the detail page, then undo puts it back', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await store.save(name: 'A', description: 'first', body: 'a');
      await store.save(name: 'B', description: 'second', body: 'b');
    });
    await open(tester, language: 'en');
    await tester.tap(find.textContaining('A').first);
    await tester.pumpAndSettle();
    expect(find.text('Instructions'), findsOneWidget);
    await tapAndSettle(tester, find.byKey(const ValueKey('skill.delete')));
    expect(store.custom.map((s) => s.id), ['b']);
    expect(find.text('Deleted “A”'), findsOneWidget);
    await tapAndSettle(tester, find.byKey(NovaFloatingNotice.actionKey));
    expect(store.custom.map((s) => s.id), ['a', 'b']);
  });

  testWidgets('a file that cannot be opened says so', (tester) async {
    pickSkillFile = () async =>
        throw const FileSystemException('denied', '/private/x.md');
    await open(tester, language: 'en');
    await tester.tap(find.byKey(const ValueKey('skills.add')));
    await tester.pumpAndSettle();
    await tapAndSettle(tester, find.text('Import from Files'));
    expect(tester.takeException(), isNull);
    expect(
      find.text('Couldn’t read that file. Try a .md text file.'),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('an undo that cannot be done says so and keeps the new one', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await store.save(name: 'A', description: 'first', body: 'a');
    });
    await open(tester, language: 'en');
    await tester.tap(find.textContaining('A').first);
    await tester.pumpAndSettle();
    await tapAndSettle(tester, find.byKey(const ValueKey('skill.delete')));
    await tester.runAsync(() async {
      await store.save(name: 'A', description: 'again', body: 'new');
    });
    await tapAndSettle(tester, find.byKey(NovaFloatingNotice.actionKey));
    expect(
      find.text('Couldn’t undo. The skill stays deleted.'),
      findsOneWidget,
    );
    expect(store.custom.single.body, 'new');
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('built-in detail shows no instructions and no delete', (
    tester,
  ) async {
    await open(tester, language: 'en');
    await tester.tap(find.text('Workspace'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('skill.enabled')), findsOneWidget);
    expect(find.text('Instructions'), findsNothing);
    expect(find.byKey(const ValueKey('skill.delete')), findsNothing);
    expect(find.byKey(const ValueKey('skill.edit')), findsNothing);
  });

  testWidgets('at 20 custom skills the add row becomes a line', (tester) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 20; i++) {
        await store.save(name: 'S$i', description: '', body: 'x');
      }
    });
    await open(tester, language: 'en');
    await tester.scrollUntilVisible(
      find.textContaining('Up to 20 custom skills'),
      300,
    );
    expect(find.byKey(const ValueKey('skills.add')), findsNothing);
  });

  group('from the skill catalog', () {
    Skill skill(String id) => builtInSkills.firstWhere((s) => s.id == id);
    late ValueNotifier<int> changes;
    late Set<String> connected;
    late List<String> asked;

    SkillSources sources() => SkillSources(
      skills: () => [
        for (final id in ['workspace', 'browser', 'photos', 'github', 'notion'])
          (
            skill: skill(id),
            access:
                skill(id).connector == null ||
                    connected.contains(skill(id).connector)
                ? const SkillAccess(ready: true)
                : SkillAccess(ready: false, connector: skill(id).connector),
          ),
        (
          skill: mcpSkill('c1a2b3', ['lookup']),
          access: const SkillAccess(ready: true),
        ),
      ],
      mcpServer: (id) => (name: 'My tools', builtin: false),
      connect: (connector) async {
        asked.add(connector);
        connected.add(connector);
        changes.value++;
        return true;
      },
      changes: changes,
    );

    setUp(() {
      changes = ValueNotifier(0);
      connected = {'notion'};
      asked = [];
    });

    testWidgets('a skill waiting for its connector is greyed with Connect, '
        'always-on has no switch, and only usable ones count', (tester) async {
      final from = sources();
      await open(tester, sources: from);
      final github = find.byKey(const ValueKey('skill.github'));
      expect(
        find.descendant(of: github, matching: find.text('要先连接「GitHub」')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: github, matching: find.byType(CupertinoSwitch)),
        findsNothing,
      );
      // Greyed, and after every skill that works now.
      expect(
        tester.getTopLeft(github).dy,
        greaterThan(
          tester.getTopLeft(find.byKey(const ValueKey('skill.notion'))).dy,
        ),
      );
      final photos = find.byKey(const ValueKey('skill.photos'));
      expect(
        find.descendant(of: photos, matching: find.text('常开')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: photos, matching: find.byType(CupertinoSwitch)),
        findsNothing,
      );
      // The user's MCP server has a section of its own, by its name.
      expect(find.text('MCP 服务'), findsOneWidget);
      expect(find.textContaining('My tools'), findsOneWidget);
      // Workspace, browser, photos, Notion and the server; not GitHub.
      expect(enabledSkillCount(store, from), 5);

      await tester.tap(find.byKey(const ValueKey('skill.connect.github')));
      await tester.pumpAndSettle();
      expect(asked, ['github']);
      expect(
        find.descendant(of: github, matching: find.byType(CupertinoSwitch)),
        findsOneWidget,
      );
      expect(enabledSkillCount(store, from), 6);
    });

    testWidgets('the detail page of a waiting skill offers Connect, not a '
        'switch', (tester) async {
      await open(tester, sources: sources());
      await tester.tap(find.text('GitHub'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('skill.needsConnection')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('skill.enabled')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('skill.connect.github')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('skill.enabled')), findsOneWidget);
    });
  });
}
