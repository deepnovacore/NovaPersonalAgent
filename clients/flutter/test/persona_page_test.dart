import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart' show CupertinoListTile;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/persona/persona.dart';
import 'package:nova_mobile/persona/persona_draft.dart';
import 'package:nova_mobile/persona/persona_file.dart';
import 'package:nova_mobile/persona/persona_page.dart';
import 'package:nova_mobile/ui/pet_avatar.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nova_mobile/ui/nova_notice.dart';

const _reply =
    '{"style":"像个靠谱的老同学：说话简短务实，偶尔损你两句，但时间和结果照常说清楚。","summary":"简短、务实、有点毒舌","sample":"又熬到这个点？明早九点有会。"}';

void main() {
  late Directory support;
  late PetAvatarStore avatar;
  late PersonaStore persona;

  setUp(() async {
    support = await Directory.systemTemp.createTemp('nova-persona-page-');
  });

  /// Stores are made inside each widget test, so their futures belong to
  /// its fake-async zone.
  Future<void> stores() async {
    SharedPreferences.setMockInitialValues({});
    avatar = PetAvatarStore(supportDirectory: () async => support);
    persona = PersonaStore();
    await persona.load();
  }

  tearDown(() async {
    if (support.existsSync()) await support.delete(recursive: true);
  });

  Future<void> pump(
    WidgetTester tester, {
    PersonaStore? store,
    Future<String> Function(List<Map<String, dynamic>>)? model,
    Future<String> Function(List<Map<String, dynamic>>, Future<void>)?
    cancellable,
    VoidCallback? onModelServices,
    void Function(BuildContext)? onSamples,
  }) async {
    // Room for the strength group above the cards.
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: PersonaPage(
          avatar: avatar,
          persona: store,
          name: 'NearSide',
          model:
              cancellable ??
              (model == null ? null : (messages, _) => model(messages)),
          onModelServices: onModelServices,
          onSamples: onSamples,
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> idea(WidgetTester tester, String text) async {
    await tester.enterText(find.byKey(const ValueKey('persona.idea')), text);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('persona.idea.go')));
    await tester.pumpAndSettle();
  }

  /// Lets the undo bar time out so no timer outlives the test.
  Future<void> settleBar(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
  }

  testWidgets('persona strength switches and the example line follows', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await stores();
    await pump(tester, store: persona);
    expect(find.text('个性浓度'), findsOneWidget);
    expect(find.text('明天上午 10 点提醒你交报销，记下了。'), findsOneWidget);
    await tester.tap(find.text('不加'));
    await tester.pumpAndSettle();
    expect(persona.persona.strength, PersonaStrength.off);
    expect(find.text('明天上午 10 点提醒你交报销。'), findsOneWidget);
    await tester.tap(find.text('满满'));
    await tester.pumpAndSettle();
    expect(persona.persona.strength, PersonaStrength.standard);
    expect(find.text('好的，明天上午 10 点提醒你交报销，到时候我叫你。'), findsOneWidget);
  });

  testWidgets('a line becomes a personality only after a preview, and undo '
      'takes it back', (tester) async {
    // Room for the preset row above the idea card.
    tester.view.physicalSize = const Size(800, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await stores();
    final asked = <List<Map<String, dynamic>>>[];
    await pump(
      tester,
      store: persona,
      model: (messages) async {
        asked.add(messages);
        return _reply;
      },
    );
    expect(find.text('编辑人设'), findsOneWidget);
    expect(find.bySemanticsLabel('换形象'), findsOneWidget);
    expect(find.text('温和、直接，偶尔开个玩笑'), findsOneWidget);
    // Every reviewed public preset is offered.
    expect(find.byType(ChoiceChip), findsNWidgets(publicPersonaPresets.length));
    await idea(tester, '像个靠谱的老同学，说话简短，偶尔损我两句');
    expect(
      jsonDecode(asked.single.last['content'] as String)['idea'],
      '像个靠谱的老同学，说话简短，偶尔损我两句',
    );
    expect(find.text('它会这样跟你说话'), findsOneWidget);
    expect(find.text('「又熬到这个点？明早九点有会。」'), findsOneWidget);
    expect(find.text('性格：简短、务实、有点毒舌'), findsOneWidget);
    // Nothing changes until it is chosen.
    expect(persona.persona.style, '');

    // The preset row sits above, so the card may start below the fold.
    await tester.ensureVisible(
      find.byKey(const ValueKey('persona.idea.other')),
    );
    await tester.tap(find.byKey(const ValueKey('persona.idea.other')));
    await tester.pumpAndSettle();
    expect(
      jsonDecode(asked.last.last['content'] as String)['previous'],
      startsWith('像个靠谱的老同学'),
    );

    await tester.tap(find.text('就用这个'));
    await tester.pumpAndSettle();
    expect(persona.persona.style, startsWith('像个靠谱的老同学'));
    expect(persona.persona.summary, '简短、务实、有点毒舌');
    expect(find.text('已换成新性格'), findsOneWidget);
    expect(find.text('简短、务实、有点毒舌'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(persona.persona.style, '');
    expect(persona.persona.summary, isNull);
    await settleBar(tester);
  });

  testWidgets('without a cloud model the line itself can be used', (
    tester,
  ) async {
    await stores();
    var setup = 0;
    await pump(
      tester,
      store: persona,
      model: (_) async => throw StateError('no_model'),
      onModelServices: () => setup++,
    );
    await idea(tester, '毒舌但心软的猫');
    expect(find.textContaining('没有配置云端模型'), findsOneWidget);
    await tester.tap(find.text('配置模型'));
    expect(setup, 1);
    await tester.tap(find.text('就用这句'));
    await tester.pumpAndSettle();
    expect(persona.persona.style, '毒舌但心软的猫');
    expect(persona.persona.summary, isNull);
    await settleBar(tester);
  });

  testWidgets('a reply that is not a draft says so and changes nothing', (
    tester,
  ) async {
    await stores();
    await pump(tester, store: persona, model: (_) async => 'sure!');
    await idea(tester, '老派绅士');
    expect(find.text('没生成出来，再试一次。'), findsOneWidget);
    expect(persona.persona.style, '');
  });

  testWidgets('a persona file is previewed, then applied with undo', (
    tester,
  ) async {
    await stores();
    PersonaPage.showImport = true;
    addTearDown(() => PersonaPage.showImport = false);
    final previous = pickPersonaFile;
    addTearDown(() => pickPersonaFile = previous);
    pickPersonaFile = () async => Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'format': 'nova-persona',
          'version': 1,
          'name': '小满',
          'style': {'zh-CN': '慢条斯理，爱讲道理', 'en': 'Unhurried'},
          'extra': 'ignored',
        }),
      ),
    );
    await pump(
      tester,
      store: persona,
      model: (_) async => '{"summary":"慢条斯理","sample":"别急，我们一件一件来。"}',
    );
    await tester.tap(find.text('导入人设文件'));
    await tester.pumpAndSettle();
    expect(find.text('小满'), findsOneWidget);
    expect(find.text('「别急，我们一件一件来。」'), findsOneWidget);
    expect(find.text('性格：慢条斯理'), findsOneWidget);
    await tap(tester, find.byKey(const ValueKey('persona.import.use')));
    expect(persona.persona.name, '小满');
    expect(persona.persona.style, '慢条斯理，爱讲道理');
    expect(find.text('已换成小满'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(persona.persona.name, defaultAssistantName);
    await settleBar(tester);

    pickPersonaFile = () async => Uint8List.fromList(utf8.encode('{}'));
    await tester.tap(find.text('导入人设文件'));
    await tester.pumpAndSettle();
    expect(find.text('这不是一个能用的人设文件。'), findsOneWidget);
  });

  testWidgets('the 已换成 bar with undo goes away on its own', (tester) async {
    await stores();
    PersonaPage.showImport = true;
    addTearDown(() => PersonaPage.showImport = false);
    final previous = pickPersonaFile;
    addTearDown(() => pickPersonaFile = previous);
    pickPersonaFile = () async => Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'format': 'nova-persona',
          'version': 1,
          'name': '小满',
          'style': {'zh-CN': '慢条斯理', 'en': 'Unhurried'},
        }),
      ),
    );
    await pump(tester, store: persona);
    await tester.tap(find.text('导入人设文件'));
    await tester.pumpAndSettle();
    await tap(tester, find.byKey(const ValueKey('persona.import.use')));
    expect(find.text('已换成小满'), findsOneWidget);
    // An action no longer pins the bar (Flutter's default since 3.29).
    await tester.pump(const Duration(seconds: 7));
    await tester.pumpAndSettle();
    expect(find.text('已换成小满'), findsNothing);
    expect(persona.persona.name, '小满');
  });

  testWidgets('undoing an import puts the portrait back too', (tester) async {
    await stores();
    PersonaPage.showImport = true;
    addTearDown(() => PersonaPage.showImport = false);
    final previous = pickPersonaFile;
    addTearDown(() => pickPersonaFile = previous);
    final png = await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawRect(
        const Rect.fromLTWH(0, 0, 8, 8),
        Paint()..color = const Color(0xff237c68),
      );
      final image = await recorder.endRecording().toImage(8, 8);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data!.buffer.asUint8List();
    });
    pickPersonaFile = () async => Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'format': 'nova-persona',
          'version': 1,
          'name': '小满',
          'avatar': 'data:image/png;base64,${base64Encode(png!)}',
        }),
      ),
    );
    await pump(tester, store: persona);
    await tester.tap(find.text('导入人设文件'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.byKey(const ValueKey('persona.import.use')),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('persona.import.use')));
      for (var i = 0; i < 50 && persona.persona.name != '小满'; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });
    await tester.pump();
    expect(persona.persona.name, '小满');
    expect(avatar.hasCustom, isTrue);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('撤销'));
      for (
        var i = 0;
        i < 50 && persona.persona.name != defaultAssistantName;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });
    await tester.pump();
    expect(avatar.hasCustom, isFalse);
    expect(persona.persona.name, defaultAssistantName);
    // The bar went up in real time; take it down so its timer goes too.
    NovaFloatingNotice.dismiss();
    await tester.pumpAndSettle();
  });

  Uint8List importFile() => Uint8List.fromList(
    utf8.encode(
      jsonEncode({
        'format': 'nova-persona',
        'version': 1,
        'name': '小满',
        'style': {'zh-CN': '慢条斯理，爱讲道理', 'en': 'Unhurried'},
      }),
    ),
  );

  for (final accept in [false, true]) {
    testWidgets(
      '${accept ? 'using' : 'dismissing'} an import cancels its sample line',
      (tester) async {
        await stores();
        PersonaPage.showImport = true;
        addTearDown(() => PersonaPage.showImport = false);
        final previous = pickPersonaFile;
        addTearDown(() => pickPersonaFile = previous);
        pickPersonaFile = () async => importFile();
        final reply = Completer<String>();
        var cancelled = false;
        await pump(
          tester,
          store: persona,
          cancellable: (messages, signal) {
            unawaited(signal.then((_) => cancelled = true));
            return reply.future;
          },
        );
        await tester.tap(find.text('导入人设文件'));
        await tester.pump();
        await tester.pump();
        // The card is up while its sample line is still being written.
        expect(find.text('小满'), findsOneWidget);
        expect(
          tester
              .widget<CupertinoListTile>(
                find.byKey(const ValueKey('persona.import')),
              )
              .onTap,
          isNull,
          reason: 'still reading',
        );
        await tester.ensureVisible(
          find.byKey(const ValueKey('persona.import.other')),
        );
        // The spinner is still turning; step, don't settle.
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(
          find.byKey(
            ValueKey(accept ? 'persona.import.use' : 'persona.import.other'),
          ),
        );
        await tester.pumpAndSettle();
        expect(cancelled, isTrue);
        // Reading is over: the row can be used again.
        expect(
          tester
              .widget<CupertinoListTile>(
                find.byKey(const ValueKey('persona.import')),
              )
              .onTap,
          isNotNull,
        );
        // A late answer for the dropped import changes nothing.
        reply.complete('{"summary":"慢条斯理","sample":"别急。"}');
        await tester.pumpAndSettle();
        expect(find.text('「别急。」'), findsNothing);
        await settleBar(tester);
      },
    );
  }

  testWidgets('a second tap while a change is being written is held', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    avatar = PetAvatarStore(supportDirectory: () async => support);
    Completer<void>? gate;
    persona = PersonaStore(
      preferences: () async {
        await gate?.future;
        return SharedPreferences.getInstance();
      },
    );
    await persona.load();
    await pump(
      tester,
      store: persona,
      model: (_) async => throw StateError('no_model'),
    );
    await idea(tester, '老派绅士');
    FilledButton use() => tester.widget<FilledButton>(
      find.byKey(const ValueKey('persona.idea.use')),
    );
    expect(use().onPressed, isNotNull);
    gate = Completer<void>();
    await tester.tap(find.byKey(const ValueKey('persona.idea.use')));
    await tester.pump();
    expect(use().onPressed, isNull, reason: 'being written');
    gate.complete();
    await tester.pumpAndSettle();
    expect(persona.persona.style, '老派绅士');
    expect(persona.persona.version, 1);
    expect(find.text('已换成新性格'), findsOneWidget);
    await settleBar(tester);
  });

  testWidgets('an undo refused after the page is gone says nothing to it', (
    tester,
  ) async {
    await stores();
    await pump(tester, store: persona);
    await tester.tap(find.byKey(const ValueKey('persona.name')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '阿简');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    final undo = tester
        .widget<GestureDetector>(find.byKey(NovaFloatingNotice.actionKey))
        .onTap;
    // The persona moves on, so this undo will be refused as stale.
    await persona.apply(name: '小满', style: '');
    await tester.pumpWidget(const SizedBox());
    undo!();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('renaming goes through the sheet and can be undone', (
    tester,
  ) async {
    await stores();
    await pump(tester, store: persona);
    await tester.tap(find.byKey(const ValueKey('persona.name')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '阿简');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(persona.persona.name, '阿简');
    expect(find.text('编辑人设'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(persona.persona.name, defaultAssistantName);
    await settleBar(tester);
  });

  testWidgets('a Space that owns its persona elsewhere shows the portrait and '
      'the name only; the sample card shows only when there are samples', (
    tester,
  ) async {
    await stores();
    await pump(tester);
    expect(find.bySemanticsLabel('换形象'), findsOneWidget);
    expect(find.byKey(const ValueKey('persona.idea')), findsNothing);
    expect(find.text('导入人设文件'), findsNothing);
    expect(find.text('换个示例人物看看'), findsNothing);
    var opened = 0;
    await pump(tester, onSamples: (_) => opened++);
    await tester.tap(find.text('换个示例人物看看'));
    expect(opened, 1);
    expect(find.text('在体验空间里，不动你的数据'), findsOneWidget);
  });

  test('a summary is written, else read off the style, else the default', () {
    expect(personaSummary(const Persona(summary: '简短'), 'zh'), '简短');
    expect(personaSummary(const Persona(style: '温柔耐心。说话慢。'), 'zh'), '温柔耐心');
    expect(personaSummary(Persona(style: '长' * 30), 'zh'), '${'长' * 24}…');
    expect(personaSummary(Persona.initial, 'en'), 'Warm, direct, the odd joke');
    // Only reviewed public characters (docs/ASSET_PUBLICATION.md).
    expect(publicPersonaPresets.map((p) => p.id), [
      'nova',
      'sprig',
      'mallow',
      'pip',
    ]);
  });

  test('presets are named in the interface language', () {
    final names = {
      for (final p in publicPersonaPresets)
        p.id: (presetName(p, 'zh'), presetName(p, 'en')),
    };
    expect(names['sprig'], ('芽芽', 'Sprig'));
    expect(names['mallow'], ('棉棉', 'Mallow'));
    expect(names['pip'], ('啾啾', 'Pip'));
    expect(names['nova'], ('NearSide', 'NearSide'));
  });

  testWidgets('a preset installs no portrait copy, and undo brings the '
      'template back', (tester) async {
    tester.view.physicalSize = const Size(800, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await stores();
    await pump(tester, store: persona);
    Future<void> choose(String label, bool Function() done) async {
      await tester.runAsync(() async {
        await tester.tap(find.widgetWithText(ChoiceChip, label));
        for (var i = 0; i < 100 && !done(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();
        }
      });
      await tester.pump();
    }

    await choose('芽芽', () => persona.persona.preset == 'sprig');
    expect(persona.persona.name, '芽芽');
    // The preset's built-in portrait shows; no copy of it is installed.
    expect(avatar.hasCustom, isFalse);
    NovaFloatingNotice.dismiss();
    await tester.pumpAndSettle();

    await choose('NearSide', () => persona.persona.preset == 'nova');
    expect(persona.persona.name, defaultAssistantName);
    // The built-in default, not a copy of it.
    expect(avatar.hasCustom, isFalse);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('撤销'));
      for (var i = 0; i < 100 && persona.persona.preset != 'sprig'; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });
    await tester.pump();
    expect(persona.persona.preset, 'sprig');
    expect(avatar.hasCustom, isFalse);
    NovaFloatingNotice.dismiss();
    await tester.pumpAndSettle();
  });

  test('the summary survives a round trip and a bad one is dropped', () {
    const value = Persona(name: '阿简', style: 's', summary: '简短');
    expect(Persona.fromJson(value.toJson()), value);
    expect(
      Persona.fromJson({'name': '阿简', 'summary': 'x' * 80}).summary,
      isNull,
    );
  });

  test('a draft reply is checked before it is shown', () {
    expect(acceptPersonaDraft('```json\n$_reply\n```').summary, '简短、务实、有点毒舌');
    expect(
      () => acceptPersonaDraft('{"style":"a","sample":"b"}'),
      throwsFormatException,
    );
    expect(
      acceptPersonaDraft(
        '{"summary":"慢","sample":"嗯"}',
        style: '慢条斯理<!--x',
      ).style,
      '慢条斯理x',
    );
    // A pasted key never reaches the model, and a line of only a key is
    // nothing to draft.
    expect(
      () => personaDraftMessages(
        language: 'zh',
        assistantName: 'NearSide',
        hint: 'sk-proj-abcdefghijklmnopqrstuvwxyz0123456789',
      ),
      throwsArgumentError,
    );
    final named = personaDraftMessages(
      language: 'zh',
      assistantName: 'sk-proj-abcdefghijklmnopqrstuvwxyz0123456789',
      style: '慢条斯理',
    );
    expect(
      jsonDecode(named.last['content'] as String)['assistant_name'],
      defaultAssistantName,
    );
  });

  test('persona files are read as untrusted data', () {
    List<int> bytes(Map<String, Object?> value) =>
        utf8.encode(jsonEncode(value));
    final file = parsePersonaFile(
      bytes({
        'format': 'nova-persona',
        'version': 1,
        'name': ' 小满 ',
        'style': {'zh-CN': ' 慢 ', 'en': 'Slow'},
      }),
      'en',
    );
    expect(file.name, '小满');
    expect(file.style, 'Slow');
    expect(file.avatar, isNull);
    for (final bad in [
      {'format': 'other', 'version': 1, 'name': 'a'},
      {'format': 'nova-persona', 'version': 2, 'name': 'a'},
      {'format': 'nova-persona', 'version': 1, 'name': ''},
      {'format': 'nova-persona', 'version': 1, 'name': 'a', 'style': '<!--'},
      {'format': 'nova-persona', 'version': 1, 'name': 'a', 'avatar': 'x'},
      {
        'format': 'nova-persona',
        'version': 1,
        'name': 'sk-proj-abcdefghijklmnopqrstuvwxyz0123',
      },
    ]) {
      expect(
        () => parsePersonaFile(bytes(bad), 'zh'),
        throwsFormatException,
        reason: '$bad',
      );
    }
    expect(
      () => parsePersonaFile(List.filled(personaFileMaxBytes + 1, 32), 'zh'),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          'persona_file_too_large',
        ),
      ),
    );
  });
}
