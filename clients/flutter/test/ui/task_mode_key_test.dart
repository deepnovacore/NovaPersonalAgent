import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_mobile/persona/persona.dart';
import 'package:nova_mobile/persona/user_name.dart';
import 'package:nova_mobile/sync/settings_sync.dart';
import 'package:nova_mobile/sync/task_mode.dart';
import 'package:nova_mobile/ui/home_header.dart';
import 'package:nova_mobile/ui/pet_avatar.dart';
import 'package:nova_mobile/ui/task_mode_key.dart';
import 'package:nova_mobile/ui/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Board task-permission-1209: the Tasks tab's shield and the Space's task
// mode behind it.

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('nova-task-mode-'));
  tearDown(() {
    TaskModeStore.reset();
    dir.deleteSync(recursive: true);
  });

  Widget header(TaskModeStore store, {String language = 'zh'}) => MaterialApp(
    theme: novaTheme(),
    home: Scaffold(
      appBar: NovaHomeHeader(
        avatar: PetAvatarStore(),
        language: language,
        trailing: WorksKey(onPressed: () {}, language: language),
        speaker: TaskModeKey(store: store, language: language),
      ),
    ),
  );

  testWidgets('the shield shows the mode; the pull-down lists three and the '
      'note, and a choice takes effect at once', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = TaskModeStore.of(dir);
    await tester.pumpWidget(header(store));
    expect(find.byIcon(LucideIcons.shieldCheck), findsOneWidget);
    expect(find.byTooltip('任务权限'), findsOneWidget);

    // Top right, clear of the pet, the works key to its left.
    final shield = tester.getRect(find.byKey(const ValueKey('tasks.mode')));
    final pet = tester.getRect(find.byKey(const ValueKey('home-pet')));
    final works = tester.getRect(find.byKey(const ValueKey('tasks.works')));
    expect(shield.right, lessThanOrEqualTo(375 - 16 + .5));
    expect(shield.left, greaterThanOrEqualTo(works.right));
    expect(works.left, greaterThan(pet.right));

    await tester.tap(find.byKey(const ValueKey('tasks.mode')));
    await tester.pumpAndSettle();
    expect(find.text('任务执行权限'), findsOneWidget);
    for (final m in TaskMode.values) {
      expect(find.byKey(ValueKey('tasks.mode:${m.wire}')), findsOneWidget);
    }
    expect(find.text('自动执行'), findsOneWidget);
    expect(find.text('修改前确认'), findsOneWidget);
    expect(find.text('只读'), findsOneWidget);
    // As wide as its rows (feedback 12-12 ④), its end under the shield.
    final menu = tester.getRect(
      find
          .ancestor(
            of: find.byKey(const ValueKey('tasks.mode:auto')),
            matching: find.byType(IntrinsicWidth),
          )
          .first,
    );
    expect(menu.width, lessThan(296));
    expect(menu.width, greaterThanOrEqualTo(200));
    expect((menu.right - shield.right).abs(), lessThan(1));
    // Explanations wait behind the ⓘ.
    expect(find.byKey(const ValueKey('tasks.mode.footer')), findsNothing);
    expect(find.text('每次修改前需点按「允许」'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('tasks.mode.info')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tasks.mode.footer')), findsOneWidget);
    expect(find.textContaining('始终需要确认'), findsOneWidget);
    expect(find.text('每次修改前需点按「允许」'), findsOneWidget);
    // The current one carries the check.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('tasks.mode:auto')),
        matching: find.byIcon(LucideIcons.check),
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('tasks.mode:confirm')));
    await tester.pumpAndSettle();
    expect(store.value, TaskMode.confirm);
    expect(find.text('任务执行权限'), findsNothing);
    expect(find.byIcon(LucideIcons.shieldQuestion), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('tasks.mode')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tasks.mode:read_only')));
    await tester.pumpAndSettle();
    expect(store.value, TaskMode.readOnly);
    expect(find.byIcon(LucideIcons.eye), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('English labels', (tester) async {
    final store = TaskModeStore.of(dir);
    await tester.pumpWidget(header(store, language: 'en'));
    expect(find.byTooltip('Task permissions'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tasks.mode')));
    await tester.pumpAndSettle();
    expect(find.text('Run automatically'), findsOneWidget);
    expect(find.text('Confirm before changes'), findsOneWidget);
    expect(find.text('Read only'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tasks.mode.info')));
    await tester.pumpAndSettle();
    expect(find.textContaining('always need confirmation'), findsOneWidget);
  });

  test(
    'the phone keeps the task mode per Space and reads auto as unset',
    () async {
      SharedPreferences.setMockInitialValues({});
      final names = UserNameStore();
      await names.load();
      final persona = PersonaStore();
      await persona.load();
      final store = TaskModeStore.of(dir);
      final binding = PhoneSettingsBinding(names, persona, null, null, store);
      expect(binding.read()[taskModeKey], isNull);
      expect(binding.read().containsKey(taskModeKey), isTrue);
      await binding.write({taskModeKey: 'read_only'});
      expect(store.value, TaskMode.readOnly);
      expect(binding.read()[taskModeKey], 'read_only');
      // Read back from the file by a fresh store.
      TaskModeStore.reset();
      expect(TaskModeStore.of(dir).value, TaskMode.readOnly);
      // An unknown value or null is auto.
      await TaskModeStore.of(dir).set(TaskMode.confirm);
      await PhoneSettingsBinding(
        names,
        persona,
        null,
        null,
        TaskModeStore.of(dir),
      ).write({taskModeKey: null});
      expect(TaskModeStore.of(dir).value, TaskMode.auto);
      await TaskModeStore.forget(dir);
      expect(File('${dir.path}/task-mode.json').existsSync(), isFalse);
    },
  );
}
