import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/call/call_task.dart';
import 'package:nova_mobile/persona/persona.dart';
import 'package:nova_mobile/personal/local_diary.dart';
import 'package:nova_mobile/ui/home_tab_bar.dart';
import 'package:nova_mobile/ui/strings.dart';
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
        strength: PersonaStrength.standard,
      );
      expect(
        personaContext(persona, userName: row['user_name'] as String),
        row['expected'],
        reason: jsonEncode(row),
      );
    }
  });

  test(
    'the default persona reads 诺诺 in Chinese and Nova in English; an old Nova reads as it',
    () {
      expect(assistantNameIn('NearSide', 'zh'), '诺诺');
      expect(assistantNameIn('NearSide', 'en'), 'Nova');
      expect(assistantNameIn('NearSide', ''), 'NearSide');
      expect(assistantNameIn('Nova', 'zh'), '诺诺');
      expect(assistantNameIn('nova', 'en'), 'Nova');
      expect(assistantNameIn(' Nova ', ''), 'NearSide');
      expect(assistantNameIn('芽芽', 'en'), '芽芽');
      expect(Persona.fromJson({'name': 'Nova'}).name, 'NearSide');
      expect(named('和 NearSide 聊聊', '诺诺'), '和诺诺聊聊');
      expect(named('Talk to NearSide', 'Nova'), 'Talk to Nova');
      expect(named('{app} 和 NearSide', '诺诺'), 'NearSide 和诺诺');
      expect(presetName(publicPersonaPresets.first, 'zh'), '诺诺');
      expect(presetName(publicPersonaPresets.first, 'en'), 'Nova');
      // The prompts call the default Nova, so only Chinese needs a name line.
      expect(personaContext(Persona.initial, language: 'zh'), contains('诺诺'));
      expect(personaContext(Persona.initial, language: 'en'), isNull);
    },
  );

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
        'NearSide',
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

  bool wellFormed(String text) =>
      text.runes.every((r) => r < 0xD800 || r > 0xDFFF);

  test('limits cut by character, never through an emoji or a flag', () {
    // 501 emoji are 1002 UTF-16 units; the cut keeps whole ones only.
    final stored = Persona.fromJson({'name': 'x', 'style': '😀' * 501});
    expect(wellFormed(stored.style), isTrue);
    expect(stored.style, '😀' * 500);
    expect(clipUtf16('a🇨🇳🇨🇳', 5), 'a🇨🇳');
    expect(clipUtf16('short', 40), 'short');
    // The gist shows 24 characters as seen, so a family stays whole.
    final family = '👨‍👩‍👧' * 30;
    expect(personaSummary(Persona(style: family), 'zh'), '${'👨‍👩‍👧' * 24}…');
    final context = personaStyleContext('好' * 999 + '😀😀')!;
    expect(wellFormed(context), isTrue);
    expect(context, contains('好' * 999));
    expect(context, isNot(contains('😀')));
  });

  test(
    'a load queues behind a write, so no write meets an unread store',
    () async {
      SharedPreferences.setMockInitialValues({
        personaPreferenceKey: jsonEncode(
          const Persona(name: '阿简', style: '温和', version: 5).toJson(),
        ),
      });
      final gate = Completer<void>();
      final store = PersonaStore(
        preferences: () async {
          await gate.future;
          return SharedPreferences.getInstance();
        },
      );
      final loading = store.load();
      // Issued while the first read is still out: it waits its turn.
      final applying = store.apply(name: '小满', style: '', expectedVersion: 5);
      gate.complete();
      await loading;
      expect((await applying).name, '阿简');
      expect(store.persona.name, '小满');
      expect(store.persona.version, 6);
      // A later load reads what the write left.
      await store.load();
      expect(store.persona.name, '小满');
    },
  );

  group('strength and scopes', () {
    const style = '温和，爱用比喻。';

    test('defaults are light and everything but tasks', () {
      expect(Persona.initial.strength, PersonaStrength.light);
      expect(Persona.initial.scopes, {
        PersonaScope.chat,
        PersonaScope.diary,
        PersonaScope.memory,
        PersonaScope.impression,
      });
    });

    test('stored personas without the fields read as the defaults', () {
      final old = Persona.fromJson({'name': '阿简', 'style': style});
      expect(old.strength, PersonaStrength.light);
      expect(old.scopes, defaultPersonaScopes);
      final broken = Persona.fromJson({
        'name': '阿简',
        'strength': 'loud',
        'scopes': 'all',
      });
      expect(broken.strength, PersonaStrength.light);
      expect(broken.scopes, defaultPersonaScopes);
      final some = Persona.fromJson({
        'name': '阿简',
        'strength': 'standard',
        'scopes': ['tasks', 'chat', 'nope', 3],
      });
      expect(some.strength, PersonaStrength.standard);
      expect(some.scopes, {PersonaScope.chat, PersonaScope.tasks});
      expect(Persona.fromJson({'scopes': []}).scopes, isEmpty);
    });

    test('round trips through json', () {
      final persona = Persona(
        name: '阿简',
        style: style,
        strength: PersonaStrength.off,
        scopes: {PersonaScope.tasks, PersonaScope.diary},
      );
      final json = jsonDecode(jsonEncode(persona.toJson()));
      expect(json['strength'], 'off');
      expect(json['scopes'], ['diary', 'tasks']);
      expect(Persona.fromJson(json), persona);
    });

    test('off sends only the names', () {
      final context = personaContext(
        const Persona(name: '阿简', style: style, strength: PersonaStrength.off),
        userName: '阿林',
      )!;
      expect(context, contains('user_selected_names'));
      expect(context, isNot(contains('user_role_setting')));
      expect(
        personaContext(
          const Persona(style: style, strength: PersonaStrength.off),
        ),
        isNull,
      );
    });

    test('light keeps the style to tone, standard does not say so', () {
      final light = personaContext(const Persona(style: style))!;
      final standard = personaContext(
        const Persona(style: style, strength: PersonaStrength.standard),
      )!;
      expect(light, contains(lightStyleLine));
      expect(light, contains('No catchphrases, interjections or roleplay'));
      expect(standard, isNot(contains(lightStyleLine)));
      for (final text in [light, standard]) {
        expect(text, contains('不要写括号里的动作、神态或旁白'));
        expect(text, contains('<user_role_setting>'));
      }
    });

    test('a scope that is off drops the style but keeps the names', () {
      const persona = Persona(name: '阿简', style: style);
      expect(
        personaContext(persona, scope: PersonaScope.chat),
        contains('<user_role_setting>'),
      );
      final tasks = personaContext(persona, scope: PersonaScope.tasks)!;
      expect(tasks, contains('阿简'));
      expect(tasks, isNot(contains('user_role_setting')));
      expect(personaStyleFor(persona, PersonaScope.tasks), isNull);
      expect(personaStyleFor(persona, PersonaScope.diary), isNotNull);
      expect(
        personaStyleFor(
          const Persona(style: style, scopes: {PersonaScope.tasks}),
          PersonaScope.tasks,
        ),
        isNotNull,
      );
    });

    test(
      'the store keeps strength and scopes across apply and reload',
      () async {
        SharedPreferences.setMockInitialValues({});
        final store = PersonaStore();
        await store.load();
        final before = await store.updateStrength(
          strength: PersonaStrength.standard,
          scopes: {PersonaScope.chat, PersonaScope.tasks},
        );
        expect(before.version, 0);
        expect(store.persona.version, 1);
        await store.apply(name: '阿简', style: style);
        expect(store.persona.strength, PersonaStrength.standard);
        expect(store.persona.scopes, {PersonaScope.chat, PersonaScope.tasks});
        await store.updateStrength(strength: PersonaStrength.off);
        expect(store.persona.scopes, {PersonaScope.chat, PersonaScope.tasks});
        final again = PersonaStore();
        await again.load();
        expect(again.persona, store.persona);
        expect(again.persona.name, '阿简');
        expect(again.persona.strength, PersonaStrength.off);
      },
    );
  });

  group('copy follows the assistant name', () {
    tearDown(() => activeAssistantName = defaultAssistantName);

    test('a CJK name drops the spaces around it, a Latin one keeps them', () {
      expect(named('和 NearSide 聊聊', '啾啾'), '和啾啾聊聊');
      expect(named('NearSide 做好的网页', '啾啾'), '啾啾做好的网页');
      expect(named('Talk it over with NearSide', '啾啾'), 'Talk it over with 啾啾');
      expect(named('和 NearSide 聊聊', 'Pip'), '和 Pip 聊聊');
      expect(named('NearSideCore 显示在上层', '啾啾'), 'NearSideCore 显示在上层');
      expect(named('打开 {app} 查看结果', '啾啾'), '打开 NearSide 查看结果');
      // No name set yet: the product's name stays.
      expect(named('和 NearSide 聊聊'), '和 NearSide 聊聊');
      // An emoji is not Chinese: the space after it stays.
      expect(named('📞 NearSide took a call', 'Nova'), '📞 Nova took a call');
      expect(named('📞 NearSide 替你接了电话', '诺诺'), '📞 诺诺替你接了电话');
    });

    test('shared strings and the chat tab use the active name', () {
      activeAssistantName = '啾啾';
      expect(tr('zh', 'Talk it over with NearSide'), '和啾啾聊聊');
      expect(tr('en', 'Talk it over with NearSide'), 'Talk it over with 啾啾');
      expect(HomeTab.chat.label('zh'), '啾啾');
    });
  });
}
