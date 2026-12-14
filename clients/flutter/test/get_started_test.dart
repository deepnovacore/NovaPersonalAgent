import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/experience/experience_reveal.dart';
import 'package:nova_mobile/experience/get_started.dart';
import 'package:nova_mobile/persona/persona.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Calls {
  PersonaPreset? preset;
  String? name;
  var join = 0, code = 0, apiKey = 0, local = 0, finish = 0;
}

Future<_Calls> _pump(
  WidgetTester tester, {
  String language = 'zh',
  Size size = const Size(800, 1800),
}) async {
  SharedPreferences.setMockInitialValues({});
  ExperienceReveal.reset();
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final calls = _Calls();
  await tester.pumpWidget(
    MaterialApp(
      // The floating assistant would keep pumpAndSettle busy forever.
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: child!,
      ),
      home: GetStartedFlow(
        language: language,
        onCreate: (preset, name) async {
          calls.preset = preset;
          calls.name = name;
        },
        onScanToJoin: () => calls.join++,
        onExperienceCode: (_) async {
          calls.code++;
          return false;
        },
        onApiKey: () => calls.apiKey++,
        onLocalModel: () => calls.local++,
        onFinish: () => calls.finish++,
      ),
    ),
  );
  await tester.pump();
  return calls;
}

void main() {
  testWidgets('meet an assistant, rename it, start, then the model cards', (
    tester,
  ) async {
    final calls = await _pump(tester);
    expect(find.text('先认识一下'), findsOneWidget);
    expect(find.text('你好，我是诺诺'), findsOneWidget);
    expect(find.text('我在，随时叫我'), findsOneWidget);
    expect(find.text('开始'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('getstarted.preset.mallow')));
    await tester.pumpAndSettle();
    expect(find.text('你好，我是棉棉'), findsOneWidget);
    expect(find.text('今天过得怎么样？'), findsOneWidget);
    // The pencil edits the name in place; no sheet asks for a Space name.
    await tester.tap(find.byKey(const ValueKey('meet.edit')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('meet.name.field')), '糯糯');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('你好，我是糯糯'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('getstarted.choose')));
    await tester.pumpAndSettle();
    expect(calls.preset?.id, 'mallow');
    expect(calls.name, '糯糯');
    expect(find.text('接一个模型'), findsOneWidget);

    // The experience code is hidden until the title is held for 5 seconds.
    expect(find.byKey(const ValueKey('getstarted.code')), findsNothing);
    final title = find.byKey(const ValueKey('getstarted.title'));
    var hold = await tester.startGesture(tester.getCenter(title));
    await tester.pump(const Duration(milliseconds: 4900));
    await hold.up();
    await tester.pumpAndSettle();
    expect(calls.code, 0);
    expect(find.byKey(const ValueKey('getstarted.code')), findsNothing);
    hold = await tester.startGesture(tester.getCenter(title));
    await tester.pump(const Duration(seconds: 5));
    await hold.up();
    await tester.pumpAndSettle();
    expect(calls.code, 1);
    expect(ExperienceReveal.revealed.value, isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('experience_revealed'), isTrue);

    // Revealed, it stays: the card opens the same dialog.
    await tester.tap(find.byKey(const ValueKey('getstarted.code')));
    await tester.pumpAndSettle();
    expect(calls.code, 2);
    await tester.tap(find.byKey(const ValueKey('getstarted.apikey')));
    await tester.tap(find.byKey(const ValueKey('getstarted.local')));
    expect(calls.apiKey, 1);
    expect(calls.local, 1);
    await tester.tap(find.text('先跳过'));
    expect(calls.finish, 1);
  });

  testWidgets('an emptied name falls back to the assistant\'s own', (
    tester,
  ) async {
    final calls = await _pump(tester);
    await tester.tap(find.byKey(const ValueKey('getstarted.preset.pip')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('meet.edit')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('meet.name.field')), '  ');
    await tester.tap(find.byKey(const ValueKey('getstarted.choose')));
    await tester.pumpAndSettle();
    expect(calls.preset?.id, 'pip');
    expect(calls.name, '啾啾');
  });

  testWidgets('scan to join leaves the flow to the join page', (tester) async {
    final calls = await _pump(tester, language: 'en');
    expect(find.text('Hi, I’m Nova'), findsOneWidget);
    await tester.tap(find.text('Scan to join'));
    expect(calls.join, 1);
  });

  testWidgets('the smallest iPhone fits every assistant without overflow', (
    tester,
  ) async {
    await _pump(tester, language: 'en', size: const Size(320, 568));
    expect(tester.takeException(), isNull);
    for (final id in ['nova', 'sprig', 'mallow', 'pip']) {
      expect(find.byKey(ValueKey('getstarted.preset.$id')), findsOneWidget);
    }
  });

  testWidgets('a name the persona store refuses never reaches onCreate', (
    tester,
  ) async {
    final calls = await _pump(tester);
    await tester.tap(find.byKey(const ValueKey('meet.edit')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('meet.name.field')),
      '👩\u200d💻',
    );
    await tester.tap(find.byKey(const ValueKey('getstarted.choose')));
    await tester.pumpAndSettle();
    expect(find.text('这个名字用不了，换一个试试'), findsOneWidget);
    expect(calls.preset, isNull);
  });

  testWidgets('screen readers can pick an assistant and edit its name', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester);
    await tester.tap(find.bySemanticsLabel('棉棉'));
    await tester.pumpAndSettle();
    expect(find.text('你好，我是棉棉'), findsOneWidget);
    final edit = tester.getSemantics(find.bySemanticsLabel('编辑名字'));
    expect(edit.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    semantics.dispose();
  });
}
