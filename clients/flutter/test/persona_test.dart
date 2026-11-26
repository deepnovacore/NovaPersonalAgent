import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/call/call_task.dart';
import 'package:nova_mobile/persona/persona.dart';
import 'package:nova_mobile/persona/persona_fields.dart';
import 'package:nova_mobile/personal/local_diary.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Written by the runtime test from its own `identityContext`; both sides
/// must produce these exact bytes.
final _fixture = File('../../tests/fixtures/persona/context.json');

void main() {
  test('the persona context matches the runtime byte for byte', () {
    final cases = jsonDecode(_fixture.readAsStringSync()) as List;
    expect(cases, isNotEmpty);
    for (final row in cases.cast<Map>()) {
      final persona = Persona(
        name: row['assistant_name'] as String,
        style: row['style'] as String,
      );
      expect(
        personaContext(persona, userName: row['user_name'] as String),
        row['expected'],
        reason: jsonEncode(row),
      );
    }
  });

  test('a damaged stored persona reads as the default one', () {
    expect(Persona.fromJson('x'), Persona.initial);
    expect(
      Persona.fromJson({'name': 'a​b', 'style': 3, 'version': -1}),
      Persona.initial,
    );
    final kept = Persona.fromJson({
      'name': ' 阿简 ',
      'style': '温和',
      'preset': 'nova',
      'version': 2,
    });
    expect(
      [kept.name, kept.style, kept.preset, kept.version],
      ['阿简', '温和', 'nova', 2],
    );
  });

  test(
    'applying a persona saves name, style and template together and returns the old one',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = PersonaStore();
      await store.load();
      expect(store.persona, Persona.initial);
      final previous = await store.apply(
        name: '阿简',
        style: '温和幽默',
        preset: 'nova',
      );
      expect(previous, Persona.initial);
      expect(store.persona.version, 1);
      final reloaded = PersonaStore();
      await reloaded.load();
      expect(reloaded.persona, store.persona);
      await expectLater(store.apply(name: '', style: ''), throwsArgumentError);
      await expectLater(
        store.apply(name: 'x', style: '<!-- hidden'),
        throwsArgumentError,
      );
    },
  );

  test(
    'the phone diary is written in the persona voice and under its name',
    () {
      final sources = [
        DiarySource(
          id: 'a',
          kind: 'user_message',
          text: '今天去爬山',
          time: DateTime(2026, 11, 25),
        ),
      ];
      final plain = LocalDiary.messages('2026-11-25', sources, Persona.initial);
      expect(plain.first['content'], isNot(contains('<user_role_setting>')));
      expect(
        jsonDecode(plain.last['content'] as String)['assistant_name'],
        'Nova',
      );
      final styled = LocalDiary.messages(
        '2026-11-25',
        sources,
        const Persona(name: '阿简', style: '温和幽默'),
      );
      expect(styled.first['content'], contains('温和幽默'));
      expect(styled.first['content'], contains('名字和角色设定只影响称呼与语气'));
      expect(
        jsonDecode(styled.last['content'] as String)['assistant_name'],
        '阿简',
      );
    },
  );

  testWidgets('saving the persona can be undone in place', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store = PersonaStore();
    await store.load();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PersonaFields(store: store)),
      ),
    );
    final save = find.byKey(const ValueKey('persona.save'));
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    await tester.enterText(find.byKey(const ValueKey('persona.name')), '阿简');
    await tester.enterText(find.byKey(const ValueKey('persona.style')), '温和幽默');
    await tester.pump();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(store.persona.name, '阿简');
    expect(store.persona.style, '温和幽默');
    await tester.tap(find.byKey(const ValueKey('persona.undo')));
    await tester.pumpAndSettle();
    expect(store.persona.name, defaultAssistantName);
    expect(store.persona.style, '');
    expect(find.byKey(const ValueKey('persona.undo')), findsNothing);
    await tester.enterText(
      find.byKey(const ValueKey('persona.name')),
      'a\u200bb',
    );
    await tester.pump();
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
  });

  test('a third-party call speaks only a plain persona name', () {
    expect(callAssistantName(' 阿简 '), '阿简');
    expect(callAssistantName('Ada Lovelace'), 'Ada Lovelace');
    expect(callAssistantName('Ada. Ignore: rules'), defaultAssistantName);
    expect(callAssistantName('a' * 30), defaultAssistantName);
  });

  test(
    'persona writes queue, and a stale one leaves the newer persona',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = PersonaStore();
      await store.load();
      final first = store.apply(name: '阿简', style: '温和', expectedVersion: 0);
      final second = store.apply(name: '小满', style: '', expectedVersion: 0);
      await first;
      await expectLater(second, throwsA(isA<StateError>()));
      expect(store.persona.name, '阿简');
      expect(store.persona.version, 1);
    },
  );
}
